import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// Tells sdtv just before the machine sleeps and just after it wakes.
///
/// On a docked Deck, switching the TV off sends HDMI-CEC standby and SteamOS
/// suspends. Without notice mpv froze mid-stream, then on wake played its
/// leftover buffer (through the Deck's speakers while the TV reconnected)
/// and failed on a connection that had died hours before.
abstract class SleepWatcher {
  /// [goingToSleep] is true before sleep (sleep waits for the returned
  /// future, a few seconds at most) and false after waking.
  set onSleep(Future<void> Function(bool goingToSleep)? callback);

  Future<void> dispose();

  /// logind on Linux; does nothing elsewhere and under `flutter test`.
  factory SleepWatcher.platform() {
    final test = Platform.environment['FLUTTER_TEST'] == 'true';
    if (!kIsWeb && Platform.isLinux && !test) return DBusSleepWatcher();
    return NoSleepWatcher();
  }
}

class NoSleepWatcher implements SleepWatcher {
  @override
  set onSleep(Future<void> Function(bool goingToSleep)? callback) {}

  @override
  Future<void> dispose() async {}
}

/// logind's `PrepareForSleep` signal, plus a "delay" sleep lock so the
/// pause reaches mpv before the machine stops: logind waits for the lock to
/// be released, up to its InhibitDelayMaxSec (5 s by default).
class DBusSleepWatcher implements SleepWatcher {
  DBusSleepWatcher({DBusClient Function()? connect})
    : _connect = connect ?? DBusClient.system {
    unawaited(_start());
  }

  final DBusClient Function() _connect;
  DBusClient? _client;
  StreamSubscription<DBusSignal>? _signals;
  ResourceHandle? _lock;
  Future<void> Function(bool goingToSleep)? _callback;
  bool _disposed = false;

  /// Longest sdtv holds up sleep, whatever the callback does.
  static const _callbackLimit = Duration(seconds: 3);

  static const _name = 'org.freedesktop.login1';
  static const _manager = 'org.freedesktop.login1.Manager';
  static final _path = DBusObjectPath('/org/freedesktop/login1');

  @visibleForTesting
  bool get holdsLock => _lock != null;

  @override
  set onSleep(Future<void> Function(bool goingToSleep)? callback) =>
      _callback = callback;

  Future<void> _start() async {
    try {
      final client = _client = _connect();
      _signals = DBusSignalStream(
        client,
        sender: _name,
        interface: _manager,
        name: 'PrepareForSleep',
        signature: DBusSignature('b'),
      ).listen((s) => unawaited(_onPrepare(s.values.first.asBoolean())));
      await _takeLock();
    } catch (e) {
      debugPrint('sdtv: sleep watch unavailable: $e');
    }
  }

  Future<void> _onPrepare(bool goingToSleep) async {
    if (_disposed) return;
    debugPrint('sdtv: ${goingToSleep ? 'going to sleep' : 'woke up'}');
    try {
      await _callback?.call(goingToSleep).timeout(_callbackLimit);
    } catch (e) {
      debugPrint('sdtv: sleep callback: $e');
    }
    if (goingToSleep) {
      _releaseLock(); // now let it sleep
    } else {
      await _takeLock(); // ready for the next one
    }
  }

  Future<void> _takeLock() async {
    final client = _client;
    if (client == null || _lock != null || _disposed) return;
    try {
      final reply = await DBusRemoteObject(client, name: _name, path: _path)
          .callMethod(_manager, 'Inhibit', const [
            DBusString('sleep'),
            DBusString('sdtv'),
            DBusString('Pause video before sleep'),
            DBusString('delay'),
          ], replySignature: DBusSignature('h'));
      _lock = (reply.returnValues.first as DBusUnixFd).handle;
    } catch (e) {
      // Still told about sleep, just without the head start.
      debugPrint('sdtv: sleep delay lock unavailable: $e');
    }
  }

  void _releaseLock() {
    final lock = _lock;
    _lock = null;
    if (lock == null) return;
    try {
      lock.toFile().closeSync();
    } catch (e) {
      debugPrint('sdtv: sleep lock release: $e');
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _releaseLock();
    await _signals?.cancel();
    await _client?.close();
    _client = null;
  }
}
