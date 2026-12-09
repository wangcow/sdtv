import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:sdtv_core/sdtv_core.dart';

/// On-disk TV guide, one file per provider, so the guide shows at launch
/// without waiting on the panel. Disposable: losing it only costs a refetch.
///
/// Retention:
/// - programmes that have ended are dropped on every load and save;
/// - nothing more than [keepAhead] into the future is kept;
/// - a channel not fetched for [forgetChannelAfter] is forgotten;
/// - at most [maxChannels] per provider, most recently fetched kept;
/// - a provider file untouched for [forgetSourceAfter] is deleted by [sweep].
class EpgDiskCache {
  EpgDiskCache({Directory? root}) : _root = root;

  static const keepAhead = Duration(hours: 48);
  static const forgetChannelAfter = Duration(days: 3);
  static const forgetSourceAfter = Duration(days: 30);
  static const maxChannels = 4000;
  static const _saveDelay = Duration(seconds: 4);
  static const _version = 1;

  final Directory? _root;
  Directory? _resolvedRoot;

  String? _scope;
  Map<int, ShortEpg> _entries = {};
  Timer? _saveTimer;
  Future<void> _writing = Future.value();

  Future<Directory> rootDir() async {
    if (_resolvedRoot != null) return _resolvedRoot!;
    final injected = _root;
    if (injected != null) {
      return _resolvedRoot = await injected.create(recursive: true);
    }
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final xdg = Platform.environment['XDG_CACHE_HOME'];
    final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.cache';
    return _resolvedRoot = await Directory(
      '$base/sdtv/epg',
    ).create(recursive: true);
  }

  /// File name for [scope]. Hashed so server URLs and usernames stay out of
  /// the file system listing.
  static String fileNameFor(String scope) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (final b in utf8.encode(scope)) {
      h1 = 0x1fffffff & ((h1 ^ b) * 16777619);
      h2 = 0x1fffffff & ((h2 ^ b) * 31 + h1);
    }
    return 'guide_${h1.toRadixString(16)}${h2.toRadixString(16)}.json';
  }

  Future<File> _fileFor(String scope) async =>
      File('${(await rootDir()).path}/${fileNameFor(scope)}');

  /// Open [scope]'s guide (flushing any other open one) and return what is
  /// still worth showing.
  Future<Map<int, ShortEpg>> load(String scope, {DateTime? now}) async {
    await close();
    _scope = scope;
    _entries = {};
    try {
      final file = await _fileFor(scope);
      if (await file.exists()) {
        final text = await file.readAsString();
        final decoded = await Isolate.run(() => decodeFile(text));
        if (_scope != scope) return {};
        _entries = prune(decoded, now ?? DateTime.now());
      }
    } catch (_) {
      // Corrupt or unreadable: start empty, the next save replaces it.
      _entries = {};
    }
    return Map.of(_entries);
  }

  /// Record a fresh fetch for the open scope. Ignored when none is open.
  void put(ShortEpg epg) {
    if (_scope == null || epg.streamId == 0) return;
    _entries[epg.streamId] = epg;
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDelay, () => unawaited(flush()));
  }

  /// Write pending changes now.
  Future<void> flush() {
    final scope = _scope;
    final pending = _saveTimer != null;
    _saveTimer?.cancel();
    _saveTimer = null;
    if (scope == null || !pending) return _writing;
    final snapshot = Map.of(_entries);
    return _writing = _writing.then((_) => _write(scope, snapshot));
  }

  /// Flush and stop tracking the open scope.
  Future<void> close() async {
    final scope = _scope;
    final entries = _entries;
    await flush();
    // A load() for another scope may have run meanwhile; leave it be.
    if (_scope == scope && identical(_entries, entries)) {
      _scope = null;
      _entries = {};
    }
  }

  Future<void> _write(String scope, Map<int, ShortEpg> entries) async {
    try {
      final now = DateTime.now();
      final text = await Isolate.run(() => encodeFile(prune(entries, now)));
      final file = await _fileFor(scope);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      // Cache only; a failed write is retried on the next put.
    }
  }

  /// Delete provider files not written for [forgetSourceAfter].
  Future<void> sweep({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now()).subtract(forgetSourceAfter);
    try {
      final dir = await rootDir();
      await for (final f in dir.list()) {
        if (f is! File) continue;
        final name = f.uri.pathSegments.last;
        if (!name.startsWith('guide_')) continue;
        final stat = await f.stat();
        if (stat.modified.isBefore(cutoff) || name.endsWith('.tmp')) {
          await f.delete();
        }
      }
    } catch (_) {}
  }

  // —— Pure helpers (tested directly) ——

  /// [epg] without ended programmes or ones past [keepAhead].
  static ShortEpg trim(ShortEpg epg, DateTime now) {
    final horizon = now.add(keepAhead);
    final kept = [
      for (final p in epg.listings)
        if (p.end.isAfter(now) && p.start.isBefore(horizon)) p,
    ]..sort((a, b) => a.start.compareTo(b.start));
    return ShortEpg(
      streamId: epg.streamId,
      listings: kept,
      fetchedAt: epg.fetchedAt,
    );
  }

  /// Trim every channel, forget old or used-up ones, and cap the count.
  static Map<int, ShortEpg> prune(Map<int, ShortEpg> entries, DateTime now) {
    final forgetBefore = now.subtract(forgetChannelAfter);
    final kept = <ShortEpg>[];
    for (final e in entries.values) {
      final fetched = e.fetchedAt;
      if (fetched == null || fetched.isBefore(forgetBefore)) continue;
      final t = trim(e, now);
      // A channel with nothing left is refetched anyway; keep a recent empty
      // answer only so a panel without EPG for it is not asked again at once.
      if (t.isEmpty && !e.isEmpty) continue;
      kept.add(t);
    }
    kept.sort((a, b) => b.fetchedAt!.compareTo(a.fetchedAt!));
    return {for (final e in kept.take(maxChannels)) e.streamId: e};
  }

  static String encodeFile(Map<int, ShortEpg> entries) {
    return jsonEncode({
      'v': _version,
      'channels': [
        for (final e in entries.values)
          {
            'id': e.streamId,
            'at': e.fetchedAt!.millisecondsSinceEpoch,
            'p': [
              for (final p in e.listings)
                {
                  't': p.title,
                  's': p.start.millisecondsSinceEpoch,
                  'e': p.end.millisecondsSinceEpoch,
                  if (p.description.isNotEmpty) 'd': p.description,
                  if (p.id.isNotEmpty) 'i': p.id,
                  if (p.channelId.isNotEmpty) 'c': p.channelId,
                },
            ],
          },
      ],
    });
  }

  static Map<int, ShortEpg> decodeFile(String text) {
    final json = jsonDecode(text);
    if (json is! Map || json['v'] != _version) return {};
    final out = <int, ShortEpg>{};
    for (final c in (json['channels'] as List? ?? const [])) {
      if (c is! Map) continue;
      final id = c['id'];
      final at = c['at'];
      if (id is! int || at is! int) continue;
      final listings = <EpgProgram>[];
      for (final p in (c['p'] as List? ?? const [])) {
        if (p is! Map) continue;
        final s = p['s'];
        final e = p['e'];
        if (s is! int || e is! int) continue;
        listings.add(
          EpgProgram(
            title: '${p['t'] ?? ''}',
            start: DateTime.fromMillisecondsSinceEpoch(s),
            end: DateTime.fromMillisecondsSinceEpoch(e),
            description: '${p['d'] ?? ''}',
            id: '${p['i'] ?? ''}',
            channelId: '${p['c'] ?? ''}',
          ),
        );
      }
      out[id] = ShortEpg(
        streamId: id,
        listings: listings,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(at),
      );
    }
    return out;
  }
}
