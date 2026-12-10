import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'bitmap_overlay.dart';
import 'mpv_ipc.dart';
import 'osd_chrome.dart';
import 'play_error.dart';

/// mpv options passed through `--include` rather than the command line: an
/// option an older mpv does not know is only a warning in an included file,
/// but aborts mpv on the command line.
///
/// `target-colorspace-hint=no` (mpv 0.36+): with `--force-window=immediate`,
/// mpv 0.42 on a compositor with `wp_color_manager_v1` (GNOME 48+, recent
/// KDE) requests the colour surface twice once video starts. That is a
/// Wayland protocol error ("surface already requested"); the compositor drops
/// the connection and mpv quits a second after the picture appears. The hint
/// only matters for HDR passthrough, and IPTV is SDR.
@visibleForTesting
const mpvCompatConf = '''
target-colorspace-hint=no
''';

/// mpv key bindings while sdtv plays. Keys go back to sdtv as
/// `script-message sdtv-key <action>` so the keyboard drives the same HUD,
/// menus and channel list as the gamepad. mpv acts on none of them itself.
///
/// The gamepad is read by sdtv (`/dev/input/js*`), so mpv's own gamepad
/// input is ignored. On the Deck, Steam also injects Esc for B; sdtv drops a
/// forwarded key that lands right after a pad event.
const mpvInputConf = '''
# Navigation (same actions as the D-pad / A / B)
LEFT script-message sdtv-key left
RIGHT script-message sdtv-key right
UP script-message sdtv-key up
DOWN script-message sdtv-key down
ENTER script-message sdtv-key confirm
KP_ENTER script-message sdtv-key confirm
ESC script-message sdtv-key back
BS script-message sdtv-key back
# Playback
SPACE script-message sdtv-key playpause
p script-message sdtv-key playpause
PLAYPAUSE script-message sdtv-key playpause
m script-message sdtv-key mute
MUTE script-message sdtv-key mute
f script-message sdtv-key favorite
# Channel / seek (same as LB / RB)
PGUP script-message sdtv-key page-up
PGDWN script-message sdtv-key page-down
PREV script-message sdtv-key page-up
NEXT script-message sdtv-key page-down
PLAYLIST_PREV script-message sdtv-key page-up
PLAYLIST_NEXT script-message sdtv-key page-down
< script-message sdtv-key page-up
> script-message sdtv-key page-down
n script-message sdtv-key page-down
# Previous channel (live; the pad's is set in Settings → Player)
l script-message sdtv-key last-channel
# Menu (subs / audio / mute) and quit to the guide
TAB script-message sdtv-key menu
MENU script-message sdtv-key menu
q script-message sdtv-key quit
Q script-message sdtv-key quit
MOUSE_BTN2 script-message sdtv-key quit
# Volume keys mpv can apply directly (no sdtv state behind them)
VOLUME_UP add volume 5
VOLUME_DOWN add volume -5
# Gamepad is read by sdtv. Ignore mpv's copy so nothing fires twice.
GAMEPAD_ACTION_DOWN ignore
GAMEPAD_ACTION_RIGHT ignore
GAMEPAD_ACTION_EAST ignore
GAMEPAD_BACK ignore
GAMEPAD_DPAD_UP ignore
GAMEPAD_DPAD_DOWN ignore
GAMEPAD_DPAD_LEFT ignore
GAMEPAD_DPAD_RIGHT ignore
GAMEPAD_SHOULDER_L ignore
GAMEPAD_SHOULDER_R ignore
GAMEPAD_START ignore
GAMEPAD_GUIDE ignore
''';

/// Result of a fullscreen external [mpv] session.
class ExternalMpvResult {
  const ExternalMpvResult({
    required this.started,
    this.exitCode,
    this.error,
    this.mpvPath,
    this.busy = false,
    this.durationMs,
    this.userQuit = false,
  });

  final bool started;
  final int? exitCode;
  final String? error;
  final String? mpvPath;

  /// True when a session was already in flight (re-entry ignored).
  final bool busy;

  /// Wall time from spawn to process exit (null if never started).
  final int? durationMs;

  /// True when we called [quit]/[stop] (B / menu), not a spontaneous crash.
  final bool userQuit;

  bool get ok => started && error == null && !busy;

  /// Process died quickly without a user quit — often a bad stream URL.
  bool get failedFast =>
      started &&
      !busy &&
      !userQuit &&
      durationMs != null &&
      durationMs! < 4500;
}

/// How to invoke mpv (native binary vs Flatpak app).
class _MpvInvoke {
  const _MpvInvoke.binary(this.executable) : appId = null;

  const _MpvInvoke.flatpak(this.appId) : executable = 'flatpak';

  final String executable;
  final String? appId;

  bool get isFlatpak => appId != null;

  String get label => isFlatpak ? 'flatpak:$appId' : executable;
}

/// Spawns system/bundled **mpv** fullscreen for a single URL and waits until exit.
///
/// Phase A handoff: Flutter keeps the guide; mpv owns the picture.
/// Couch control while watching: [quit] / [cyclePause] via JSON IPC (Flutter still
/// reads `/dev/input/js*` under the fullscreen child).
class ExternalMpvLauncher {
  ExternalMpvLauncher({this.extraArgs = const []});

  /// Extra CLI flags (e.g. from env later).
  final List<String> extraArgs;

  /// Extra mpv config lines (subtitle defaults from Settings), applied from
  /// the next start. Kept in the included file: an option an older mpv lacks
  /// only warns there, where on the command line it would stop playback.
  String userConf = '';

  /// Live TV scaling: true uses the same high-quality scalers as movies;
  /// false is mpv's `profile=fast` (bilinear, cheapest). From the next start.
  bool sharpLive = true;

  Process? _process;

  /// True only while finding binary / Process.start (not for the whole play).
  bool _launching = false;

  String? _ipcPath;

  bool _userQuit = false;

  /// Quit + re-spawn mpv only when the **nest** pixel size actually changes.
  bool _restartForDisplay = false;

  /// True for the whole watch session (including brief gap during respawn).
  bool _sessionActive = false;

  /// Current stream (updated on zap) — used when respawning after dock.
  Uri? _activeUrl;
  String? _activeTitle;
  Uri? _activeFallback;
  String? _activeFallbackTitle;
  bool _vodMode = false;

  bool get isVodSession => _vodMode;

  /// Title passed to the current mpv process (channel, movie, or trailer).
  String? get activeTitle => _activeTitle;

  /// When true, playback banners stay off mpv's text OSD. The Flutter HUD
  /// bitmap owns that space. The pause / stall text menu still uses OSD.
  bool playbackBitmapHud = false;

  /// Set after `overlay-add` keeps failing for this session.
  bool bitmapOverlayBroken = false;

  /// `overlay-add` ids for the HUD bands (top bar, bottom bar).
  static const bitmapOverlayId = 2;
  static const bitmapOverlayIdBottom = 3;

  /// Centered pause / stall menu card.
  static const bitmapOverlayIdMenu = 4;

  /// Short message toast (volume, mute, retrying, notices).
  static const bitmapOverlayIdToast = 5;

  /// While the Flutter HUD is up, sdtv draws messages itself as a toast on
  /// the video instead of mpv text. Returns true when handled. [icon] is a
  /// hint: `volume`, `mute`, `retry` or null; [level] is 0..1 (volume).
  bool Function(String text, {int durationMs, double? level, String? icon})?
  onToast;

  bool _toast(String text, {int durationMs = 2000, double? level, String? icon}) {
    final hook = onToast;
    return playbackBitmapHud &&
        hook != null &&
        hook(text, durationMs: durationMs, level: level, icon: icon);
  }
  final Map<int, String> _bitmapPaths = {};
  final Set<int> _shownBitmapIds = {};

  /// One persistent IPC connection per mpv process (see [_connection]).
  MpvIpcConnection? _conn;
  String? _connPath;
  Future<MpvIpcConnection?>? _connecting;

  /// Properties mpv pushes to us (`observe_property`) instead of polling.
  static const observedProperties = ['pause', 'duration', 'osd-width', 'osd-height'];
  final Map<String, Object?> _observed = {};
  final StreamController<({String name, Object? value})> _propertyChanges =
      StreamController<({String name, Object? value})>.broadcast();

  final StreamController<String> _keyPresses =
      StreamController<String>.broadcast();

  /// Keyboard actions pressed in the mpv window (see [mpvInputConf]):
  /// `left`, `right`, `up`, `down`, `confirm`, `back`, `playpause`,
  /// `page-up`, `page-down`, `menu`, `mute`, `favorite`, `quit`.
  Stream<String> get keyPresses => _keyPresses.stream;

  /// Fires when an observed property changes (see [observedProperties]).
  Stream<({String name, Object? value})> get propertyChanges =>
      _propertyChanges.stream;

  /// Last pushed value of an observed property, or null before the first
  /// event of this mpv process.
  Object? observedProperty(String name) => _observed[name];

  /// Recent mpv log lines (for HTTP 403-style error messages).
  final List<String> _recentLog = <String>[];

  /// Dock / display-size watch while fullscreen (handheld → TV).
  Timer? _displayWatch;
  Timer? _restartDebounce;
  int? _targetW;
  int? _targetH;
  /// Size when this mpv process started (detect real nest resize).
  int? _processStartW;
  int? _processStartH;
  DateTime? _lastRestartAt;
  bool _dockHintShown = false;

  /// Gamescope kept the handheld nest after docking (TV is larger).
  /// Only a **full sdtv relaunch** from Steam gets Native 1080p.
  bool needsAppRestartForFullDisplay = false;

  bool get isRunning =>
      _process != null || _launching || _sessionActive;

  /// Steam / host noise — not a stream failure (common on Deck Game Mode).
  static bool _isNoiseLogLine(String line) {
    final lower = line.toLowerCase();
    return lower.contains('ld.so') ||
        lower.contains('gameoverlay') ||
        lower.contains('gameoverlayrenderer') ||
        lower.contains('cannot be preloaded') ||
        lower.contains('steamoverlay') ||
        lower.contains('pressure-vessel') ||
        lower.contains('libsteam') ||
        // Harmless mpv chatter
        lower.contains('ao/pulse') && lower.contains('broken pipe');
  }

  void _noteLog(String line) {
    final t = line.trim();
    if (t.isEmpty || _isNoiseLogLine(t)) return;
    _playLog('mpv: $t');
    _recentLog.add(t);
    if (_recentLog.length > 40) {
      _recentLog.removeRange(0, _recentLog.length - 40);
    }
  }

  void clearRecentLog() => _recentLog.clear();

  /// True when logs look like a real stream/network failure (not Steam noise).
  bool get hasMeaningfulStreamError {
    final blob = _recentLog.join('\n').toLowerCase();
    if (blob.isEmpty) return false;
    return RegExp(
      r'\b403\b|\b401\b|\b404\b|\b502\b|\b503\b|\b504\b|'
      r'forbidden|unauthorized|timed out|timeout|'
      r'connection refused|network is unreachable|no route to host|'
      r'failed to open|failed to recognize|error opening|opening failed|'
      r'http error|ssl|certificate|no decoder',
    ).hasMatch(blob);
  }

  /// Failures that waiting will not fix: the server refused or mpv gave up
  /// opening. Transient warnings (`timeout` while ffmpeg reconnects) are not
  /// here; they used to fail streams that were only slow to start.
  bool get hasHardStreamError {
    final blob = _recentLog.join('\n').toLowerCase();
    if (blob.isEmpty) return false;
    return RegExp(
      r'\b40[134]\b|forbidden|unauthorized|'
      r'failed to open|failed to recognize|error opening|opening failed|'
      r'no decoder|certificate',
    ).hasMatch(blob);
  }

  /// Optional diagnostics file (`SDTV_PLAY_LOG`, set by run-sdtv.sh).
  static final String? _playLogPath = () {
    final p = Platform.environment['SDTV_PLAY_LOG'];
    return (p == null || p.trim().isEmpty) ? null : p.trim();
  }();

  /// Stream URLs carry the account's username and password; keep the host.
  static String redactUrls(String line) => line.replaceAllMapped(
    RegExp(r'(https?://[^/\s]+)/\S*'),
    (m) => '${m[1]}/…',
  );

  /// [newPlay] starts a new entry; the file keeps earlier plays until it
  /// passes ~256 KB, then starts over.
  void _playLog(String message, {bool newPlay = false}) {
    final path = _playLogPath;
    if (path == null) return;
    try {
      final file = File(path);
      final restart =
          newPlay && file.existsSync() && file.lengthSync() > 256 * 1024;
      final now = DateTime.now().toIso8601String();
      final stamp = now.substring(11, 23);
      file.writeAsStringSync(
        '${newPlay ? '\n— ${now.substring(0, 10)}\n' : ''}'
        '$stamp ${redactUrls(message)}\n',
        mode: restart ? FileMode.write : FileMode.append,
      );
    } catch (_) {}
  }

  /// Classified error from mpv logs + optional stall probe (`cache`, `eof`, …).
  SdtvPlayError playError({String? stallKind}) {
    return classifyPlayError(_recentLog.join('\n'), stallKind: stallKind);
  }

  /// One-line reason for OSD (`E403  HTTP 403 Forbidden`).
  String playbackErrorCode({String fallback = 'Playback failed', String? stallKind}) {
    final e = playError(stallKind: stallKind);
    if (e.code == 'A-UNK' && fallback != 'Playback failed') {
      return fallback;
    }
    return e.line;
  }

  /// Best-effort human error from mpv logs (TiviMate-style).
  String playbackErrorHint({String? channelName}) {
    final core = playbackErrorCode();

    // Last meaningful log line for detail (truncated) — skip Steam/ld.so noise.
    String? detail;
    for (var i = _recentLog.length - 1; i >= 0; i--) {
      final line = _recentLog[i];
      if (_isNoiseLogLine(line)) continue;
      final lower = line.toLowerCase();
      if (lower.contains('http') ||
          lower.contains('error') ||
          lower.contains('failed') ||
          lower.contains('forbidden') ||
          RegExp(r'\b[45]\d\d\b').hasMatch(lower)) {
        detail = line.length > 90 ? '${line.substring(0, 87)}…' : line;
        break;
      }
    }

    final name = (channelName != null && channelName.trim().isNotEmpty)
        ? channelName.trim()
        : null;
    final buf = StringBuffer(core);
    if (name != null) buf.write('\n$name');
    if (detail != null && !detail.toLowerCase().contains(core.toLowerCase())) {
      buf.write('\n$detail');
    }
    buf.write('\nB guide · LB/RB other channel');
    return buf.toString();
  }

  /// When set, playback errors go here first (sdtv opens its error menu).
  /// Return true when handled; false falls back to mpv text.
  Future<bool> Function(String? channelName)? onPlaybackError;

  /// Show a playback error: [onPlaybackError], else multi-line mpv text.
  Future<void> showPlaybackError({String? channelName}) async {
    final hook = onPlaybackError;
    if (hook != null && await hook(channelName)) return;
    await showText(
      playbackErrorHint(channelName: channelName),
      durationMs: 5000,
    );
  }

  /// Common Flatpak app IDs for mpv (Discover / Flathub).
  static const flatpakAppIds = <String>[
    'io.mpv.Mpv',
    'org.mpv.Mpv',
  ];

  /// Locate an mpv binary or Flatpak app.
  static Future<_MpvInvoke?> _findMpv() async {
    final env = Platform.environment['SDTV_MPV_PATH'];
    if (env != null && env.isNotEmpty) {
      if (env.startsWith('flatpak:')) {
        return _MpvInvoke.flatpak(env.substring('flatpak:'.length));
      }
      if (flatpakAppIds.contains(env)) {
        return _MpvInvoke.flatpak(env);
      }
      if (await File(env).exists()) {
        return _MpvInvoke.binary(env);
      }
    }

    final home = Platform.environment['HOME'];
    final candidates = <String>[
      _besideExecutable('mpv'),
      '/usr/bin/mpv',
      '/usr/local/bin/mpv',
      '/bin/mpv',
      if (home != null) '$home/.local/bin/mpv',
    ];

    for (final id in flatpakAppIds) {
      candidates.add('/var/lib/flatpak/exports/bin/$id');
      if (home != null) {
        candidates.add('$home/.local/share/flatpak/exports/bin/$id');
      }
    }

    final pathEnv = Platform.environment['PATH'] ?? '';
    for (final dir in pathEnv.split(':')) {
      if (dir.isEmpty) continue;
      candidates.add('$dir/mpv');
      for (final id in flatpakAppIds) {
        candidates.add('$dir/$id');
      }
    }

    if (home != null) {
      candidates.add('$home/.linuxbrew/bin/mpv');
    }
    candidates.add('/home/linuxbrew/.linuxbrew/bin/mpv');

    final seen = <String>{};
    for (final c in candidates) {
      if (c.isEmpty || !seen.add(c)) continue;
      try {
        if (!await File(c).exists()) continue;
        final base = c.split('/').last;
        if (flatpakAppIds.contains(base)) {
          return _MpvInvoke.flatpak(base);
        }
        return _MpvInvoke.binary(c);
      } catch (_) {}
    }

    try {
      final r = await Process.run('sh', ['-c', 'command -v mpv']);
      if (r.exitCode == 0) {
        final p = (r.stdout as String).trim().split('\n').first.trim();
        if (p.isNotEmpty && await File(p).exists()) {
          return _MpvInvoke.binary(p);
        }
      }
    } catch (_) {}

    for (final id in flatpakAppIds) {
      try {
        final r = await Process.run('flatpak', ['info', id]);
        if (r.exitCode == 0) {
          return _MpvInvoke.flatpak(id);
        }
      } catch (_) {}
    }

    return null;
  }

  /// Path/label for diagnostics.
  static Future<String?> findMpvBinary() async {
    final inv = await _findMpv();
    return inv?.label;
  }

  static String _besideExecutable(String name) {
    try {
      final exe = Platform.resolvedExecutable;
      final dir = File(exe).parent.path;
      return '$dir/$name';
    } catch (_) {
      return name;
    }
  }

  /// Keep VAAPI hints; drop brew LD_LIBRARY_PATH so host/Flatpak mpv is clean.
  ///
  /// Also strip Steam Overlay [LD_PRELOAD] (gameoverlayrenderer) — Deck Game
  /// Mode injects it into Non-Steam games; the linker warning is harmless but
  /// was being parsed as a stream failure ("Playback failed … ld.so object…").
  /// Environment for the mpv process, built from [parent] (sdtv's own).
  ///
  /// Launch with `includeParentEnvironment: false`: Dart otherwise merges the
  /// parent back in and every key removed here would return.
  ///
  /// A Flatpak mpv has its own `/usr` (the Flatpak runtime) and finds VA-API
  /// drivers through the runtime's GL extension. Host paths like
  /// `LIBVA_DRIVERS_PATH=/usr/lib64/dri` point at nothing in the sandbox and
  /// make VA-API fail, which drops mpv to software decode.
  @visibleForTesting
  static Map<String, String> childEnvironment(
    Map<String, String> parent, {
    required bool flatpak,
  }) {
    final env = Map<String, String>.from(parent);

    final preload = env['LD_PRELOAD'];
    if (preload != null && preload.isNotEmpty) {
      final cleaned = preload
          .split(RegExp(r'[:\s]+'))
          .where((p) => p.isNotEmpty)
          .where((p) {
            final l = p.toLowerCase();
            return !l.contains('gameoverlay') &&
                !l.contains('steamoverlay') &&
                !l.contains('libsteam');
          })
          .join(':');
      if (cleaned.isEmpty) {
        env.remove('LD_PRELOAD');
      } else {
        env['LD_PRELOAD'] = cleaned;
      }
    }

    if (flatpak) {
      env
        ..remove('LD_LIBRARY_PATH')
        ..remove('LIBVA_DRIVERS_PATH')
        ..remove('LIBVA_DRIVER_NAME');
      return env;
    }

    env['LD_LIBRARY_PATH'] = '/usr/lib64:/usr/lib';
    if (parent['LIBVA_DRIVERS_PATH'] == null) {
      if (Directory('/usr/lib64/dri').existsSync()) {
        env['LIBVA_DRIVERS_PATH'] = '/usr/lib64/dri';
      } else if (Directory('/usr/lib/dri').existsSync()) {
        env['LIBVA_DRIVERS_PATH'] = '/usr/lib/dri';
      }
    }
    return env;
  }

  String _newIpcPath() {
    final n = Random().nextInt(0x7fffffff);
    return '/tmp/sdtv-mpv-$n.sock';
  }

  /// Send a JSON IPC command; waits for mpv's reply when possible.
  ///
  /// Returns false on transport failure or non-success error from mpv.
  Future<bool> sendCommand(List<Object?> command) async {
    final res = await _ipc(ipcArgs(command));
    return res != null && res['error'] == 'success';
  }

  /// mpv's `set` takes its value as text: `set sub-delay 0.3` (a JSON
  /// number) is refused as "invalid parameter", `set sub-delay "0.3"`
  /// works. Numbers and true / false become text for `set`; other commands
  /// (`add`, `seek`, …) take numbers as they are.
  @visibleForTesting
  static List<Object?> ipcArgs(List<Object?> command) {
    if (command.length < 3 || command.first != 'set') return command;
    return [
      for (var i = 0; i < command.length; i++)
        i < 2 ? command[i] : _setValue(command[i]),
    ];
  }

  static Object? _setValue(Object? v) => switch (v) {
    final int n => '$n',
    final double d => '${(d * 1000).round() / 1000}',
    true => 'yes',
    false => 'no',
    _ => v,
  };

  /// Named-argument IPC (`command` is a JSON object). Used when a positional
  /// command is rejected.
  Future<bool> sendNamedCommand(String name, Map<String, Object?> args) async {
    final res = await _ipc(<String, Object?>{'name': name, ...args});
    return res != null && res['error'] == 'success';
  }

  /// Low-level IPC: returns decoded JSON reply, or null on failure.
  ///
  /// [command] is either a JSON list (positional) or a map (named). All
  /// requests share one socket per mpv process.
  Future<Map<String, dynamic>?> _ipc(Object command) async {
    final conn = await _connection();
    if (conn == null) return null;
    final reply = await conn.request(command);
    if (reply == null) {
      if (conn.isClosed) {
        debugPrint('sdtv_player: mpv ipc closed during $command');
        return null;
      }
      debugPrint('sdtv_player: mpv ipc no reply for $command');
      // Write may still have worked (mute/volume often do).
      return {'error': 'success', 'data': null, 'assumed': true};
    }
    if (reply['error'] != null && reply['error'] != 'success') {
      debugPrint('sdtv_player: mpv ipc error ${reply['error']} for $command');
    }
    return reply;
  }

  /// The open connection for the current mpv process, opening it on demand.
  Future<MpvIpcConnection?> _connection() {
    final path = _ipcPath;
    if (path == null || !isRunning) return Future.value(null);
    final c = _conn;
    if (c != null && !c.isClosed && _connPath == path) return Future.value(c);
    return _connecting ??= _openConnection(path).whenComplete(() {
      _connecting = null;
    });
  }

  Future<MpvIpcConnection?> _openConnection(String path) async {
    _closeConnection();
    final c = await MpvIpcConnection.connect(path);
    if (c == null) return null;
    if (_ipcPath != path) {
      await c.close();
      return null;
    }
    _conn = c;
    _connPath = path;
    c.events.listen(handleMpvEvent);
    for (var i = 0; i < observedProperties.length; i++) {
      unawaited(c.request(['observe_property', i + 1, observedProperties[i]]));
    }
    return c;
  }

  /// An event from mpv's IPC socket. Public for tests.
  @visibleForTesting
  void handleMpvEvent(Map<String, dynamic> event) {
    if (event['event'] == 'client-message') {
      final args = event['args'];
      if (args is List &&
          args.length >= 2 &&
          args[0] == 'sdtv-key' &&
          args[1] is String &&
          !_keyPresses.isClosed) {
        _keyPresses.add(args[1] as String);
      }
      return;
    }
    if (event['event'] != 'property-change') return;
    final name = event['name'];
    if (name is! String) return;
    final value = event['data'];
    _observed[name] = value;
    if (!_propertyChanges.isClosed) {
      _propertyChanges.add((name: name, value: value));
    }
  }

  void _closeConnection() {
    final c = _conn;
    _conn = null;
    _connPath = null;
    _observed.clear();
    if (c != null) unawaited(c.close());
  }

  Future<Object?> getProperty(String name) async {
    final res = await _ipc(['get_property', name]);
    if (res == null || res['error'] != 'success') return null;
    return res['data'];
  }

  /// Pause / unpause via IPC. Prefer [setPaused] when driving a watch menu.
  Future<void> cyclePause() async {
    await sendCommand(['cycle', 'pause']);
  }

  Future<void> setPaused(bool paused) async {
    await sendCommand(['set', 'pause', paused ? 'yes' : 'no']);
  }

  Future<bool> isPaused() async {
    final p = await getProperty('pause');
    return p == true || p == 'yes';
  }

  /// Resume live IPTV at the **current edge** (not mid old buffer).
  ///
  /// After pause, HLS/TS windows slide; unpause alone often replays an older
  /// segment (or a different program's audio in the mux). Reloading [path]
  /// matches "go back to live" behavior.
  Future<bool> seekBy(Duration delta) async {
    return sendCommand(['seek', delta.inSeconds, 'relative']);
  }

  Future<bool> seekTo(Duration position) async {
    final s = position.inSeconds;
    return sendCommand(['seek', s < 0 ? 0 : s, 'absolute']);
  }

  Future<Duration> timePos() async {
    final raw = await getProperty('time-pos');
    if (raw is num) return Duration(milliseconds: (raw * 1000).round());
    final n = double.tryParse('$raw');
    if (n == null) return Duration.zero;
    return Duration(milliseconds: (n * 1000).round());
  }

  Future<Duration> duration() async {
    final raw = await getProperty('duration');
    if (raw is num) return Duration(milliseconds: (raw * 1000).round());
    final n = double.tryParse('$raw');
    if (n == null) return Duration.zero;
    return Duration(milliseconds: (n * 1000).round());
  }

  Future<void> resumeLiveEdge({String? title}) async {
    Uri? url = _activeUrl;
    if (url == null) {
      final path = await getProperty('path');
      if (path != null && '$path'.isNotEmpty && path != false) {
        url = Uri.tryParse('$path');
      }
    }
    if (url != null) {
      final t = (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : _activeTitle;
      await loadFile(url, title: t);
    }
    await setPaused(false);
    await setOscVisible(false);
  }

  Future<void> setOscVisible(bool always) async {
    // External live sessions run with --osc=no; keep IPC harmless if OSC absent.
    await sendCommand([
      'script-message',
      'osc-visibility',
      always ? 'always' : 'never',
      'no-osd',
    ]);
  }

  /// Set the window / OSC title (channel name).
  Future<void> setMediaTitle(String title) async {
    final t = title.trim();
    if (t.isEmpty) return;
    await sendCommand(['set', 'force-media-title', t]);
  }

  /// Cycle subtitle track (includes “no” / Off — intentional for subs).
  Future<void> cycleSubtitleTrack() async {
    await sendCommand(['cycle', 'sid']);
  }

  /// Cycle **audio** among real tracks only.
  ///
  /// Never leaves [aid]=no: mpv's plain `cycle aid` includes "no", and on many
  /// live streams returning from "no" does not restore sound until reload.
  /// Mute is a separate control ([cycleMute]).
  Future<void> cycleAudioTrack({int direction = 1}) async {
    final ids = await _trackIds('audio');
    if (ids.isEmpty) {
      // No track-list (or empty) — try soft recover then bail.
      await ensureAudioOn();
      return;
    }

    final current = await getProperty('aid');
    final curKey = _trackIdKey(current);
    var idx = ids.indexWhere((id) => _trackIdKey(id) == curKey);

    if (ids.length == 1) {
      // Single track: re-select it (recovers from accidental aid=no).
      await sendCommand(['set', 'aid', ids.first]);
      await sendCommand(['set', 'mute', 'no']);
      return;
    }

    if (idx < 0) {
      // Off or unknown → first track.
      idx = 0;
    } else {
      idx = (idx + direction) % ids.length;
      if (idx < 0) idx += ids.length;
    }
    await sendCommand(['set', 'aid', ids[idx]]);
    // Ensure we didn't mute earlier while "off".
    await sendCommand(['set', 'mute', 'no']);
  }

  /// If audio is disabled (aid=no), select the first audio track again.
  Future<void> ensureAudioOn() async {
    final aid = await getProperty('aid');
    if (aid != false && aid != 'no' && aid != null) return;
    final ids = await _trackIds('audio');
    if (ids.isNotEmpty) {
      await sendCommand(['set', 'aid', ids.first]);
    } else {
      await sendCommand(['set', 'aid', 'auto']);
      await sendCommand(['cycle', 'aid']);
    }
    await sendCommand(['set', 'mute', 'no']);
  }

  Future<List<Object>> _trackIds(String type) async {
    final raw = await getProperty('track-list');
    if (raw is! List) return const [];
    final ids = <Object>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = Map<Object?, Object?>.from(item);
      if ('${map['type']}' != type) continue;
      // Skip external-only weirdness; require an id.
      final id = map['id'];
      if (id == null) continue;
      ids.add(id);
    }
    return ids;
  }

  static String _trackIdKey(Object? id) {
    if (id == null || id == false) return 'no';
    return '$id';
  }

  Future<void> cycleSubVisibility() async {
    await sendCommand(['cycle', 'sub-visibility']);
  }

  /// Human label for current subtitles (best-effort).
  Future<String> subtitleLabel() async {
    final sid = await getProperty('sid');
    if (sid == false || sid == 'no' || sid == null) return 'Off';
    final vis = await getProperty('sub-visibility');
    if (vis == false || vis == 'no') return 'Hidden';
    final title = await getProperty('current-tracks/sub/title');
    final lang = await getProperty('current-tracks/sub/lang');
    if (title is String && title.trim().isNotEmpty) return title.trim();
    if (lang is String && lang.trim().isNotEmpty) return lang.trim();
    return 'Track $sid';
  }

  Future<String> audioLabel() async {
    final aid = await getProperty('aid');
    if (aid == false || aid == 'no' || aid == null) return 'Off (fixing…)';
    final title = await getProperty('current-tracks/audio/title');
    final lang = await getProperty('current-tracks/audio/lang');
    if (title is String && title.trim().isNotEmpty) return title.trim();
    if (lang is String && lang.trim().isNotEmpty) return lang.trim();
    return 'Track $aid';
  }

  /// Relative volume change with OSD bar + numeric readout.
  Future<void> addVolume(int delta) async {
    // osd-msg-bar shows mpv's own volume slider. With the Flutter HUD up,
    // sdtv shows a toast instead, so change it silently.
    final hud = playbackBitmapHud && onToast != null;
    var ok = await sendCommand(
      hud ? ['add', 'volume', delta] : ['osd-msg-bar', 'add', 'volume', delta],
    );
    if (!ok) {
      ok = await sendCommand(['add', 'volume', delta]);
    }
    if (!ok) return;

    final raw = await getProperty('volume');
    num? vol;
    if (raw is num) {
      vol = raw;
    } else if (raw is String) {
      vol = num.tryParse(raw);
    }
    if (vol != null) {
      // The bar spans mpv's whole range (130 by default), not 0..100:
      // above 100 mpv amplifies, which the label calls out.
      final maxRaw = await getProperty('volume-max');
      final max = maxRaw is num
          ? maxRaw
          : num.tryParse('${maxRaw ?? ''}') ?? 130;
      final label = vol > 100.5
          ? 'Volume ${vol.round()} · boost'
          : 'Volume ${vol.round()}';
      if (_toast(
        label,
        durationMs: 1200,
        level: max > 0 ? (vol / max).clamp(0.0, 1.0).toDouble() : null,
        icon: 'volume',
      )) {
        return;
      }
      await showText(label, durationMs: 900);
    } else {
      await showText(delta > 0 ? 'Volume +' : 'Volume −', durationMs: 700);
    }
  }

  Future<void> cycleMute() async {
    final hud = playbackBitmapHud && onToast != null;
    await sendCommand(
      hud ? ['cycle', 'mute'] : ['osd-msg', 'cycle', 'mute'],
    );
    final muted = await getProperty('mute');
    if (muted == true || muted == 'yes') {
      if (_toast('Muted', durationMs: 1200, icon: 'mute')) return;
      await showText('Muted', durationMs: 900);
    } else if (muted == false || muted == 'no') {
      if (_toast('Unmuted', durationMs: 1200, icon: 'volume')) return;
      await showText('Unmuted', durationMs: 900);
    }
  }

  /// Jump to playlist index (0-based). Prefer [loadFile] for live IPTV.
  Future<bool> playlistPlayIndex(int index) async {
    // playlist-play-index restarts playback; set playlist-pos often does not
    // re-open live/HLS URLs.
    var ok = await sendCommand(['playlist-play-index', index]);
    if (!ok) {
      ok = await sendCommand(['set', 'playlist-pos', index]);
    }
    return ok;
  }

  Future<bool> playlistNext() async =>
      sendCommand(['playlist-next', 'force']);

  Future<bool> playlistPrev() async =>
      sendCommand(['playlist-prev', 'force']);

  /// A short message on the video: a Flutter toast while the HUD is up
  /// ([onToast]), else mpv text (milliseconds).
  Future<void> showText(String text, {int durationMs = 2000}) async {
    if (_toast(
      text,
      durationMs: durationMs,
      icon: text.startsWith('Retrying') ? 'retry' : null,
    )) {
      return;
    }
    await sendCommand(['show-text', text, durationMs]);
  }

  static const _chromeOverlayId = 1;
  Timer? _chromeHideTimer;

  /// Whether to use mpv `osd-overlay` (ASS drawings). Off by default.
  ///
  /// Some Deck / Flatpak mpv builds treat a named-arg overlay table as fatal
  /// and **exit**. That pops Flutter back to the guide (audio just stops).
  /// Opt in with `SDTV_MPV_OVERLAY=1` once a build is known-good.
  ///
  /// Styled [show-text] (osd-ass-override) is tried first so Deck still gets
  /// a Flutter-like HUD without that IPC.
  static bool get _assOverlayEnabled =>
      Platform.environment['SDTV_MPV_OVERLAY'] == '1';

  bool _osdAssOverrideOk = false;
  bool _osdAssOverrideTried = false;

  Future<bool> _ensureOsdAssOverride() async {
    if (_osdAssOverrideTried) return _osdAssOverrideOk;
    _osdAssOverrideTried = true;
    _osdAssOverrideOk =
        await sendCommand(['set_property', 'osd-ass-override', 'v']);
    return _osdAssOverrideOk;
  }

  /// Couch chrome on the video plane. Prefers styled OSD, then overlay, then
  /// plain [showText].
  Future<void> showChromeOverlay(
    String? ass, {
    int? hideAfterMs,
    String? fallbackText,
  }) async {
    _chromeHideTimer?.cancel();
    _chromeHideTimer = null;
    final ms = hideAfterMs ?? 4000;
    if (ass != null && ass.isNotEmpty && await _ensureOsdAssOverride()) {
      await showText(ass, durationMs: ms);
      return;
    }
    if (_assOverlayEnabled && ass != null && ass.isNotEmpty) {
      final ok = await sendCommand([
        'osd-overlay',
        'id',
        _chromeOverlayId,
        'format',
        'ass-events',
        'data',
        ass,
        'res_x',
        1920,
        'res_y',
        1080,
        'z',
        20,
      ]);
      if (ok) {
        if (hideAfterMs != null && hideAfterMs > 0) {
          _chromeHideTimer = Timer(Duration(milliseconds: hideAfterMs), () {
            unawaited(_clearChromeOverlay());
          });
        }
        return;
      }
    }
    final text = fallbackText;
    if (text != null && text.isNotEmpty) {
      await showText(text, durationMs: ms);
    } else {
      await _clearChromeOverlay();
    }
  }

  Future<void> _clearChromeOverlay() async {
    _chromeHideTimer?.cancel();
    _chromeHideTimer = null;
    if (!_assOverlayEnabled) return;
    await sendCommand([
      'osd-overlay',
      {
        'id': _chromeOverlayId,
        'format': 'none',
        'data': '',
      },
    ]);
  }

  Future<void> hideChromeOverlay() => _clearChromeOverlay();

  /// OSD pixel size (`osd-width` / `osd-height`). Null until the window exists.
  Future<({int w, int h})?> osdPixelSize() async {
    final rawW = _observed['osd-width'] ?? await getProperty('osd-width');
    final rawH = _observed['osd-height'] ?? await getProperty('osd-height');
    final w = rawW is num ? rawW.toInt() : int.tryParse('$rawW') ?? 0;
    final h = rawH is num ? rawH.toInt() : int.tryParse('$rawH') ?? 0;
    if (w < 16 || h < 16) return null;
    return (w: w, h: h);
  }

  /// Composite a premultiplied BGRA bitmap on the video at ([x], [y]).
  ///
  /// Each [id] is its own overlay with its own backing file. mpv copies the
  /// file before the command returns, so the next update can overwrite it.
  /// This is not ASS `osd-overlay`.
  Future<bool> showBitmapOverlay(
    Uint8List bgra, {
    required int width,
    required int height,
    int id = bitmapOverlayId,
    int x = 0,
    int y = 0,
    int? displayWidth,
    int? displayHeight,
  }) async {
    if (!isRunning || width < 1 || height < 1) return false;
    final stride = width * 4;
    final need = stride * height;
    if (bgra.length < need) return false;
    final path = _bitmapPaths[id] ??=
        '${Directory.systemTemp.path}/sdtv-hud-$pid-$id.bgra';
    try {
      final file = File(path);
      final bytes = bgra.length == need ? bgra : Uint8List.sublistView(bgra, 0, need);
      await file.writeAsBytes(bytes, flush: false);
      final cmd = bitmapOverlayAddCommand(
        id: id,
        file: path,
        x: x,
        y: y,
        width: width,
        height: height,
        displayWidth: displayWidth,
        displayHeight: displayHeight,
      );
      var ok = await sendCommand(cmd);
      // Some builds want named args. Retry once without treating it as fatal.
      ok = ok ||
          await sendNamedCommand('overlay-add', {
            'id': id,
            'x': x,
            'y': y,
            'file': path,
            'offset': 0,
            'fmt': 'bgra',
            'w': width,
            'h': height,
            'stride': stride,
            if (displayWidth != null &&
                displayHeight != null &&
                (displayWidth != width || displayHeight != height)) ...{
              'dw': displayWidth,
              'dh': displayHeight,
            },
          });
      if (ok) _shownBitmapIds.add(id);
      return ok;
    } catch (e) {
      debugPrint('sdtv_player: bitmap overlay write failed: $e');
      return false;
    }
  }

  /// Remove one bitmap overlay, or every one shown when [id] is null.
  /// Files stay so the next show can overwrite them.
  Future<void> hideBitmapOverlay({int? id}) async {
    final ids = id == null ? _shownBitmapIds.toList() : [id];
    _shownBitmapIds.removeAll(ids);
    if (!isRunning) return;
    for (final i in ids) {
      await sendCommand(['overlay-remove', i]);
    }
  }

  void _deleteBitmapFile() {
    final paths = _bitmapPaths.values.toList();
    _bitmapPaths.clear();
    _shownBitmapIds.clear();
    for (final path in paths) {
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// Convenience: live banner on the video plane.
  Future<void> showLiveBanner({
    required String title,
    String? nowLine,
    String? nextLine,
    String? hint,
    int durationMs = 4500,
  }) {
    if (playbackBitmapHud) return Future<void>.value();
    final h = hint ?? 'A menu  ·  B guide  ·  LB/RB channel';
    final ass = liveBannerAss(
      title: title,
      nowLine: nowLine,
      nextLine: nextLine,
      hint: h,
    );
    return showChromeOverlay(
      ass,
      hideAfterMs: durationMs,
      fallbackText: liveBannerPlain(
        title: title,
        nowLine: nowLine,
        nextLine: nextLine,
        hint: h,
      ),
    );
  }

  /// Transient VOD transport HUD (seek / start) — Flutter chrome analogue.
  Future<void> showVodHud({
    required String title,
    required Duration position,
    required Duration duration,
    String hint = '←→ seek 10s  ·  A menu  ·  B back',
    int durationMs = 2200,
  }) {
    if (playbackBitmapHud) return Future<void>.value();
    final durSecs = duration.inSeconds;
    final progress = durSecs > 0 ? position.inSeconds / durSecs : 0.0;
    final timeLine = durSecs > 0
        ? '${osdFmtDuration(position)}  /  ${osdFmtDuration(duration)}'
        : osdFmtDuration(position);
    return showChromeOverlay(
      vodHudAss(
        title: title,
        timeLine: timeLine,
        progress: progress,
        hint: hint,
      ),
      hideAfterMs: durationMs,
      fallbackText: vodHudPlain(
        title: title,
        timeLine: timeLine,
        progress: progress,
        hint: hint,
      ),
    );
  }

  /// Replace current playback with [url] (reliable for live channel zap).
  Future<bool> loadFile(Uri url, {String? title}) async {
    _activeUrl = url;
    if (title != null && title.trim().isNotEmpty) {
      _activeTitle = title.trim();
    }
    // Third arg "replace" clears the current item and plays immediately.
    final ok = await sendCommand(['loadfile', url.toString(), 'replace']);
    if (!ok) {
      // Some builds want append-play style flags as separate form.
      final ok2 = await sendCommand(['loadfile', url.toString()]);
      if (!ok2) return false;
    }
    if (title != null && title.trim().isNotEmpty) {
      await setMediaTitle(title.trim());
    }
    return true;
  }

  /// True when demuxer never attached (bad URL / 403 / etc.).
  ///
  /// Do **not** treat `idle-active` as dead: `--keep-open=yes` / `--idle=yes`
  /// report idle during start, cache pause, and EOF-hold. That used to
  /// trigger an HLS `loadfile` ~2s in (same beat as the old kick-to-guide).
  Future<bool> isPlaybackUnhealthy() async {
    if (!isRunning) return true;
    final pause = await getProperty('pause');
    if (pause == true || pause == 'yes') return false;

    final cache = await getProperty('paused-for-cache');
    if (cache == true || cache == 'yes') return false;

    final path = await getProperty('path');
    final hasPath = path != null && path != false && '$path'.isNotEmpty;
    if (!hasPath) {
      // Still starting — only unhealthy if we also see a real log error.
      return hasMeaningfulStreamError;
    }

    final pos = await getProperty('time-pos');
    if (pos == null && hasMeaningfulStreamError) return true;
    return false;
  }

  /// How long a stream may take to start before it counts as failed.
  /// Live IPTV often needs several seconds (redirects, first segments).
  static const startTimeout = Duration(seconds: 8);

  /// Polls until mpv reports a play position (started), a hard error, or
  /// [timeout]. True when playback started.
  Future<bool> waitForPlayback({Duration timeout = startTimeout}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      if (!isRunning || _userQuit) return false;
      final pos = await getProperty('time-pos');
      if (pos is num) return true;
      final pause = await getProperty('pause');
      if (pause == true) return true; // user paused while it loaded
      if (hasHardStreamError) return false;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  /// Wait for the current load to start, else try [fallback] (.m3u8) once.
  /// True while a start check (first try, same-URL reload, fallback) is
  /// running: an idle mpv then means "still connecting", not "stalled".
  bool get startCheckInFlight => _startChecks > 0;
  int _startChecks = 0;

  Future<bool> waitUntilHealthyOrFallback(
    Uri? fallback, {
    String? title,
    Duration timeout = startTimeout,
  }) async {
    _startChecks++;
    try {
      return await _waitUntilHealthyOrFallback(
        fallback,
        title: title,
        timeout: timeout,
      );
    } finally {
      _startChecks--;
    }
  }

  Future<bool> _waitUntilHealthyOrFallback(
    Uri? fallback, {
    String? title,
    Duration timeout = startTimeout,
  }) async {
    if (_userQuit) return false;
    final t0 = DateTime.now();
    if (await waitForPlayback(timeout: timeout)) {
      _playLog('started in ${DateTime.now().difference(t0).inMilliseconds}ms');
      return true;
    }
    if (_userQuit || !isRunning) return false;
    _playLog(
      'no start after ${DateTime.now().difference(t0).inMilliseconds}ms '
      '(hard error: $hasHardStreamError)',
    );

    // No data and no error: many panels only start pulling a channel when
    // the first viewer asks, and that first connection can hang while it
    // spins up. A fresh request for the same URL then starts at once (the
    // same thing Retry does), so try that before the colder HLS variant.
    final primary = _activeUrl;
    if (!hasHardStreamError && primary != null) {
      _playLog('reloading the same URL');
      clearRecentLog();
      if (await loadFile(primary, title: title)) {
        final tr = DateTime.now();
        if (await waitForPlayback(timeout: timeout)) {
          final ms = DateTime.now().difference(tr).inMilliseconds;
          _playLog('reload started in ${ms}ms');
          return true;
        }
        if (_userQuit || !isRunning) return false;
        final ms = DateTime.now().difference(tr).inMilliseconds;
        _playLog(
          'reload: no start after ${ms}ms (hard error: $hasHardStreamError)',
        );
      }
    }

    if (fallback == null) {
      debugPrint('sdtv_player: stream did not start, no fallback URL');
      return false;
    }

    debugPrint('sdtv_player: stream did not start — trying fallback $fallback');
    _playLog('trying fallback $fallback');
    // Judge the fallback on its own log, not the first attempt's errors.
    clearRecentLog();
    if (!playbackBitmapHud) {
      await showText('Retrying stream (HLS)…', durationMs: 1500);
    }
    final ok = await loadFile(fallback, title: title);
    if (!ok) return false;
    final t1 = DateTime.now();
    final started = await waitForPlayback(timeout: timeout);
    _playLog(
      'fallback ${started ? 'started' : 'failed'} after '
      '${DateTime.now().difference(t1).inMilliseconds}ms',
    );
    return started;
  }

  /// Health-check after a load; on failure show a TiviMate-style error and stay.
  Future<bool> ensureHealthyOrShowError(
    Uri? fallback, {
    String? title,
    Duration timeout = startTimeout,
  }) async {
    final ok = await waitUntilHealthyOrFallback(
      fallback,
      title: title,
      timeout: timeout,
    );
    if (ok || _userQuit || !isRunning) return ok;
    await showPlaybackError(channelName: title);
    return false;
  }

  /// Legacy name — same as [waitUntilHealthyOrFallback].
  Future<bool> tryFallbackIfUnhealthy(
    Uri? fallback, {
    String? title,
    Duration timeout = startTimeout,
  }) => waitUntilHealthyOrFallback(fallback, title: title, timeout: timeout);

  /// Ask mpv to quit (falls back to [stop] kill).
  Future<void> quit() async {
    _userQuit = true;
    _restartForDisplay = false;
    _restartDebounce?.cancel();
    _chromeHideTimer?.cancel();
    _stopDisplayWatch();
    final ok = await sendCommand(['quit']);
    if (!ok) {
      await stop();
      return;
    }
    try {
      final p = _process;
      if (p != null) {
        await p.exitCode.timeout(const Duration(milliseconds: 800));
      }
    } catch (_) {
      await stop();
    }
  }

  /// Flutter [didChangeMetrics] (dock/undock).
  ///
  /// Important (Steam Deck / Gamescope):
  /// - **Native** external resolution is chosen when the **game process starts**.
  /// - Docking mid-session usually keeps the handheld nest (e.g. 1280×800 /
  ///   16:10) letterboxed on the TV — looks "almost full".
  /// - Respawning mpv inside that nest **cannot** fill the TV; only exiting
  ///   sdtv and launching again while docked gets a true 1080p nest.
  ///
  /// If Flutter's nest size actually changes, we still respawn mpv. If the
  /// physical TV is larger than the nest (typical dock), we hint to restart.
  Future<void> notifyDisplayChanged({int? width, int? height}) async {
    if (!_sessionActive || _userQuit) return;

    if (width != null && height != null && width >= 64 && height >= 64) {
      final pw = _processStartW ?? _targetW;
      final ph = _processStartH ?? _targetH;
      _targetW = width;
      _targetH = height;

      if (pw != null && ph != null) {
        final rw = (width - pw).abs() / pw;
        final rh = (height - ph).abs() / ph;
        if (rw >= 0.10 || rh >= 0.10) {
          debugPrint(
            'sdtv_player: nest resize ${pw}x$ph → ${width}x$height — respawn mpv',
          );
          _scheduleRespawn();
          return;
        }
      }
    }

    // Nest size unchanged (common on Deck dock) — check TV vs nest.
    unawaited(_checkDockLetterboxAndHint());
  }

  void _scheduleRespawn() {
    _restartDebounce?.cancel();
    _restartDebounce = Timer(const Duration(milliseconds: 700), () {
      unawaited(_requestRespawnForDisplay());
    });
  }

  Future<void> _requestRespawnForDisplay() async {
    if (!_sessionActive || _userQuit || _process == null) return;
    if (_activeUrl == null) return;
    final now = DateTime.now();
    if (_lastRestartAt != null &&
        now.difference(_lastRestartAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastRestartAt = now;
    debugPrint('sdtv_player: respawning mpv (nest size changed)');
    _restartForDisplay = true;
    final ok = await sendCommand(['quit']);
    if (!ok) {
      try {
        _process?.kill(ProcessSignal.sigterm);
      } catch (_) {}
    }
  }

  void _startDisplayWatch() {
    _stopDisplayWatch();
    _processStartW = _targetW;
    _processStartH = _targetH;
    _dockHintShown = false;
    // After dock settles, compare nest to real outputs.
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_sessionActive && !_userQuit) {
        await _checkDockLetterboxAndHint();
      }
    }());
    _displayWatch = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_checkDockLetterboxAndHint());
    });
  }

  void _stopDisplayWatch() {
    _displayWatch?.cancel();
    _displayWatch = null;
  }

  /// Detect *true* mid-dock letterbox: nest still looks like Deck handheld
  /// while an external panel is connected.
  ///
  /// Do **not** compare nest to the TV's max listed mode (often 4K) — a real
  /// 1080p Native session was false-positiving and nagging to relaunch.
  Future<void> _checkDockLetterboxAndHint() async {
    if (!_sessionActive || _userQuit || _process == null) return;

    // Prefer mpv's own window size when available (more accurate under nest).
    final ow = _asPositiveInt(await getProperty('osd-width'));
    final oh = _asPositiveInt(await getProperty('osd-height'));
    final nest = (ow != null && oh != null) ? (ow, oh) : _nestSize();
    if (nest == null) return;

    // Already a full HD+ nest → Native dock launch (or desktop). Never nag.
    if (!_looksLikeHandheldNest(nest.$1, nest.$2)) {
      needsAppRestartForFullDisplay = false;
      return;
    }

    // Only care if something larger than the Deck panel is actually connected.
    final hasExternal = await _hasExternalDisplayConnected();
    if (!hasExternal) {
      needsAppRestartForFullDisplay = false;
      return;
    }

    needsAppRestartForFullDisplay = true;
    debugPrint(
      'sdtv_player: handheld nest ${nest.$1}x${nest.$2} + external display '
      '— relaunch sdtv while docked for Native full screen',
    );

    // Fill the nest only (crop video); cannot paint outside Gamescope nest.
    await sendCommand(['set', 'panscan', '1.0']);
    await sendCommand(['set', 'keepaspect', 'yes']);
    await sendCommand(['set', 'fullscreen', 'yes']);

    if (_dockHintShown) return;
    _dockHintShown = true;
    await showText(
      'Docked · handheld resolution\n'
      'STEAM → Exit sdtv → open again\n'
      'for full TV (Native on launch)',
      durationMs: 7000,
    );
  }

  /// Deck-class nest: ~1280×800 / 800×1280 (with slack), not 1080p/4K.
  static bool _looksLikeHandheldNest(int w, int h) {
    final a = w < h ? w : h;
    final b = w < h ? h : w;
    // True full HD or higher — fine.
    if (a >= 1000 && b >= 1600) return false;
    if (w * h >= 1920 * 1000) return false;
    // Steam Deck panel and common Game Mode nest sizes.
    if (b <= 1400 && a <= 900) return true;
    // 16:10-ish under ~900p short side.
    final ar = b / a;
    if (ar >= 1.45 && ar <= 1.75 && a <= 900) return true;
    return false;
  }

  (int, int)? _nestSize() {
    try {
      final views = ui.PlatformDispatcher.instance.views;
      if (views.isNotEmpty) {
        final s = views.first.physicalSize;
        final w = s.width.round();
        final h = s.height.round();
        if (w >= 64 && h >= 64) return (w, h);
      }
    } catch (_) {}
    // Prefer live mpv window size when Flutter view is wrong/obscured.
    // (filled asynchronously elsewhere; sync fallback below)
    if (_targetW != null && _targetH != null) {
      return (_targetW!, _targetH!);
    }
    if (_processStartW != null && _processStartH != null) {
      return (_processStartW!, _processStartH!);
    }
    return null;
  }

  /// True when a non-eDP connector reports connected (HDMI/DP dock).
  static Future<bool> _hasExternalDisplayConnected() async {
    try {
      final drm = Directory('/sys/class/drm');
      if (!await drm.exists()) return false;
      await for (final ent in drm.list(followLinks: true)) {
        final name = ent.path.split('/').last.toLowerCase();
        // Skip card node itself; want cardN-CONNECTOR.
        if (!name.contains('-')) continue;
        // Internal Deck panel — not "docked to TV".
        if (name.contains('edp') || name.contains('dsi') || name.contains('lvds')) {
          continue;
        }
        final statusFile = File('${ent.path}/status');
        if (!await statusFile.exists()) continue;
        final status = (await statusFile.readAsString()).trim().toLowerCase();
        if (status == 'connected') return true;
      }
    } catch (e) {
      debugPrint('sdtv_player: drm external probe failed: $e');
    }
    return false;
  }

  static int? _asPositiveInt(Object? v) {
    if (v == null) return null;
    if (v is int) return v > 0 ? v : null;
    if (v is double) return v > 0 ? v.round() : null;
    return int.tryParse('$v');
  }

  /// Snapshot Flutter view physical size (Gamescope nest) if available.
  void _seedTargetFromFlutterViews() {
    try {
      final views = ui.PlatformDispatcher.instance.views;
      if (views.isEmpty) return;
      final s = views.first.physicalSize;
      final w = s.width.round();
      final h = s.height.round();
      if (w >= 64 && h >= 64) {
        _targetW = w;
        _targetH = h;
        debugPrint('sdtv_player: seed display target ${w}x$h');
      }
    } catch (e) {
      debugPrint('sdtv_player: seed display target failed: $e');
    }
  }

  /// Play fullscreen until quit.
  ///
  /// [playlist] optional multi-entry list (category / favorites). Enables
  /// keyboard PGUP/PGDWN and in-process zap via [playlistPlayIndex].
  ///
  /// [fallbackUrl] optional HLS (.m3u8) URL tried if the primary stream fails
  /// to start (Xtream .ts → .m3u8).
  ///
  /// On display size change (Deck dock), the process is **respawned** with the
  /// current channel URL so Gamescope opens a full-size window — geometry
  /// changes on a live mpv process do not work under Gamescope.
  ///
  /// Re-entrant: if already running, returns [ExternalMpvResult.busy].
  Future<ExternalMpvResult> playFullscreen(
    Uri url, {
    List<({String title, Uri uri})>? playlist,
    int startIndex = 0,
    Uri? fallbackUrl,
    String? fallbackTitle,
    bool vod = false,
    Duration? startAt,
  }) async {
    if (_launching || _process != null || _sessionActive) {
      debugPrint('sdtv_player: playFullscreen ignored (already running)');
      return const ExternalMpvResult(started: false, busy: true);
    }

    _sessionActive = true;
    _launching = true;
    _userQuit = false;
    _vodMode = vod;
    _restartForDisplay = false;
    _dockHintShown = false;
    // Fresh watch — only set again if we detect dock letterboxing mid-session.
    needsAppRestartForFullDisplay = false;
    clearRecentLog();
    _playLog('play $url${vod ? ' (vod)' : ''}', newPlay: true);
    final startedAt = DateTime.now();

    // Track active media for dock respawn (zap updates via [loadFile]).
    final entries = playlist;
    final useListInitial = entries != null && entries.length > 1;
    final list = useListInitial ? entries : null;
    final start =
        list != null ? startIndex.clamp(0, list.length - 1) : 0;
    if (list != null) {
      _activeUrl = list[start].uri;
      _activeTitle = list[start].title;
    } else {
      _activeUrl = url;
      _activeTitle = (playlist != null && playlist.isNotEmpty)
          ? playlist.first.title
          : 'sdtv';
    }
    _activeFallback = fallbackUrl;
    _activeFallbackTitle = fallbackTitle ?? _activeTitle;

    Directory? confDir;
    try {
      final inv = await _findMpv();
      if (inv == null) {
        return const ExternalMpvResult(
          started: false,
          error:
              'mpv not found. On Deck: Desktop → Discover → install “mpv” '
              '(Flatpak io.mpv.Mpv), or set SDTV_MPV_PATH in ~/sdtv/sdtv.env '
              '(e.g. flatpak:io.mpv.Mpv or /usr/bin/mpv).',
        );
      }

      confDir = await Directory.systemTemp.createTemp('sdtv_mpv_');
      final confFile = File('${confDir.path}/input.conf');
      await confFile.writeAsString(mpvInputConf);
      final optsFile = File('${confDir.path}/sdtv.conf');
      await optsFile.writeAsString('$mpvCompatConf$userConf');

      // Intentionally no "force OSC on pause" script: OSC seek on live
      // rewinds the demuxer cache (old segment / wrong program audio).

      // First launch may use full playlist; dock respawns use current URL only.
      var firstLaunch = true;
      int? lastCode;
      var anyStarted = false;

      while (!_userQuit) {
        _launching = true;
        _restartForDisplay = false;
        _seedTargetFromFlutterViews();

        final ipcPath = _newIpcPath();
        _ipcPath = ipcPath;
        try {
          final stale = File(ipcPath);
          if (await stale.exists()) await stale.delete();
        } catch (_) {}

        final playUrl = _activeUrl ?? url;
        final playTitle =
            (_activeTitle != null && _activeTitle!.trim().isNotEmpty)
                ? _activeTitle!.trim()
                : 'sdtv';
        final fb = _activeFallback ?? fallbackUrl;
        final fbTitle = _activeFallbackTitle ?? fallbackTitle ?? playTitle;

        final sessionList = firstLaunch ? list : null;
        final useList = sessionList != null;
        String? playlistPath;
        if (sessionList != null) {
          playlistPath = '${confDir.path}/session.m3u';
          final buf = StringBuffer('#EXTM3U\n');
          for (final e in sessionList) {
            final title = e.title.replaceAll('\n', ' ').replaceAll(',', ' ');
            buf.writeln('#EXTINF:-1,$title');
            buf.writeln(e.uri.toString());
          }
          await File(playlistPath).writeAsString(buf.toString());
        }

        final geoArgs = <String>[];
        if (_targetW != null &&
            _targetH != null &&
            _targetW! >= 64 &&
            _targetH! >= 64) {
          final geo = '${_targetW}x$_targetH';
          geoArgs.addAll(['--geometry=$geo', '--autofit=$geo']);
        }

        final mpvArgs = <String>[
          '--fullscreen',
          '--force-window=immediate',
          // Stay in the player if a live item EOFs. keep-open=no exits mpv
          // → Flutter pops the guide. Do not set idle=yes: health check
          // used to treat idle-active as "dead" and reload HLS (~2s hitch).
          '--keep-open=yes',
          '--no-terminal',
          // sdtv's options only: no user mpv.conf, input.conf or scripts
          // (files named on this command line still load), and none of mpv's
          // built-in keys (speed, loop, screenshot, wheel seek on live).
          '--no-config',
          '--no-input-default-bindings',
          '--msg-level=all=warn',
          '--title=sdtv',
          '--force-media-title=$playTitle',
          '--input-conf=${confFile.path}',
          // Options newer mpv builds need; an included file only warns on an
          // option an older mpv lacks, where the command line would abort.
          '--include=${optsFile.path}',
          '--input-ipc-server=$ipcPath',
          // No OSC: stock seek bar on live IPTV jumps into the old cache.
          // Couch chrome is the Flutter HUD bitmap (overlay-add), not OSC.
          '--osc=no',
          '--osd-bar=yes',
          '--osd-level=1',
          '--osd-duration=2000',
          '--osd-font-size=42',
          '--osd-border-size=3',
          '--osd-color=#FFFFFFFF',
          '--osd-border-color=#CC000000',
          '--osd-align-x=center',
          '--osd-align-y=bottom',
          '--osd-margin-y=52',
          '--osd-bold=yes',
          if (vod) ...[
            '--force-seekable=yes',
            '--hr-seek=yes',
            if (startAt != null && startAt.inSeconds > 5)
              '--start=${startAt.inSeconds}',
          ] else ...[
            '--force-seekable=no',
            '--hr-seek=no',
          ],
          '--keepaspect=yes',
          '--keepaspect-window=no',
          '--video-unscaled=no',
          '--panscan=0',
          '--border=no',
          '--hwdec=vaapi,vaapi-copy,auto-copy,auto',
          // Live: cheapest scale so 60fps holds. VOD: lanczos (mpv default)
          // — profile=fast is bilinear and looks soft on movies.
          // Movies, and live when Settings → Player → Live TV picture is
          // Sharp: lanczos. Smooth live: profile=fast (bilinear, soft).
          if (vod || sharpLive) ...[
            '--scale=lanczos',
            '--cscale=lanczos',
            '--dscale=mitchell',
            '--correct-downscaling=yes',
            '--sigmoid-upscaling=yes',
            '--dither-depth=auto',
          ] else
            '--profile=fast',
          // Live drops a late frame rather than drift behind the broadcast.
          vod ? '--framedrop=no' : '--framedrop=vo',
          ...geoArgs,
          ...extraArgs,
          if (useList) ...[
            '--playlist=$playlistPath',
            '--playlist-start=$start',
          ] else
            playUrl.toString(),
        ];

        late final String finalExec;
        late final List<String> finalArgv;
        if (inv.isFlatpak) {
          finalExec = 'flatpak';
          finalArgv = <String>[
            'run',
            '--filesystem=/tmp',
            '--filesystem=host',
            '--device=all',
            inv.appId!,
            ...mpvArgs,
          ];
        } else {
          finalExec = inv.executable;
          finalArgv = mpvArgs;
        }

        debugPrint(
          'sdtv_player: external mpv ${inv.label} → $finalExec '
          '${firstLaunch ? '' : '(display respawn) '}'
          '${finalArgv.length > 24 ? '${finalArgv.take(20).join(' ')} …' : finalArgv.join(' ')}',
        );

        final proc = await Process.start(
          finalExec,
          finalArgv,
          mode: ProcessStartMode.normal,
          environment: childEnvironment(
            Platform.environment,
            flatpak: inv.isFlatpak,
          ),
          includeParentEnvironment: false,
        );
        _process = proc;
        _launching = false;
        firstLaunch = false;
        anyStarted = true;
        _startDisplayWatch();

        unawaited(proc.stdout.drain<void>());
        unawaited(
          proc.stderr.transform(SystemEncoding().decoder).forEach((line) {
            if (line.trim().isNotEmpty) {
              _noteLog(line);
              debugPrint('mpv: $line');
            }
          }),
        );

        final hint = useList
            ? 'A pause · B back · LB/RB ch · ↑↓ vol'
            : 'A pause · B back · ↑↓ vol';
        unawaited(() async {
          await Future<void>.delayed(const Duration(milliseconds: 600));
          if (_process != proc || _userQuit) return;
          // The Flutter HUD already shows its own hint line. Plain mpv text
          // is only the fallback when that bitmap HUD is not running.
          if (!playbackBitmapHud) await sendCommand(['show-text', hint, 2800]);
          final ok = await waitUntilHealthyOrFallback(
            fb,
            title: fbTitle,
          );
          if (!ok && _process == proc && !_userQuit && !_restartForDisplay) {
            await showPlaybackError(channelName: fbTitle);
          }
          if (_process == proc && !_userQuit) {
            await sendCommand(['set', 'fullscreen', 'yes']);
          }
        }());

        lastCode = await proc.exitCode;
        _stopDisplayWatch();
        if (identical(_process, proc)) {
          _process = null;
        }
        _cleanupIpc();

        if (_userQuit) break;

        if (_restartForDisplay) {
          _restartForDisplay = false;
          // Let Gamescope finish settling on the new output.
          await Future<void>.delayed(const Duration(milliseconds: 400));
          if (_userQuit) break;
          debugPrint('sdtv_player: re-launching mpv after display change');
          continue;
        }

        // Natural exit (stream death / crash) — end session.
        break;
      }

      final durationMs = DateTime.now().difference(startedAt).inMilliseconds;
      return ExternalMpvResult(
        started: anyStarted,
        exitCode: lastCode,
        mpvPath: inv.label,
        durationMs: durationMs,
        userQuit: _userQuit,
      );
    } catch (e, st) {
      _stopDisplayWatch();
      _process = null;
      _cleanupIpc();
      debugPrint('sdtv_player: mpv spawn failed: $e\n$st');
      return ExternalMpvResult(
        started: false,
        error: 'Failed to start mpv: $e',
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
        userQuit: _userQuit,
      );
    } finally {
      _sessionActive = false;
      _launching = false;
      _restartForDisplay = false;
      playbackBitmapHud = false;
      bitmapOverlayBroken = false;
      _restartDebounce?.cancel();
      _stopDisplayWatch();
      _deleteBitmapFile();
      _activeUrl = null;
      _activeTitle = null;
      _activeFallback = null;
      _activeFallbackTitle = null;
      final dir = confDir;
      if (dir != null) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  void _cleanupIpc() {
    _closeConnection();
    final path = _ipcPath;
    _ipcPath = null;
    if (path == null) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Kill a session we started (sign-out / app exit / B while watching).
  Future<void> stop() async {
    _userQuit = true;
    _restartForDisplay = false;
    playbackBitmapHud = false;
    _restartDebounce?.cancel();
    _chromeHideTimer?.cancel();
    _stopDisplayWatch();
    _deleteBitmapFile();
    final p = _process;
    _launching = false;
    if (p != null) {
      // Prefer graceful quit (IPC while process still "running") then SIGTERM.
      try {
        await sendCommand(['quit']);
      } catch (_) {}
      try {
        p.kill(ProcessSignal.sigterm);
      } catch (_) {}
      try {
        await p.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        try {
          p.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }
    }
    _process = null;
    _cleanupIpc();
  }
}
