import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sdtv_core/sdtv_core.dart';

/// TMDB's trending / popular lists, kept on disk
/// (`~/.cache/sdtv/tmdb_lists.json`) so Home opens with its rows and TMDB is
/// asked at most every [keep].
class DiscoverCache {
  DiscoverCache({Directory? root, DateTime Function()? clock})
    : _root = root,
      _clock = clock ?? DateTime.now,
      _persist = true;

  /// Kept in memory only (widget tests: no file I/O on the fake clock).
  DiscoverCache.memory({DateTime Function()? clock})
    : _root = null,
      _clock = clock ?? DateTime.now,
      _persist = false;

  static const keep = Duration(hours: 12);

  final Directory? _root;
  final DateTime Function() _clock;
  final bool _persist;
  Map<String, dynamic>? _data;

  Future<File> _file() async {
    final root = _root;
    if (root != null) {
      await root.create(recursive: true);
      return File('${root.path}/tmdb_lists.json');
    }
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final xdg = Platform.environment['XDG_CACHE_HOME'];
    final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.cache';
    final dir = await Directory('$base/sdtv').create(recursive: true);
    return File('${dir.path}/tmdb_lists.json');
  }

  Future<Map<String, dynamic>> _load() async {
    final have = _data;
    if (have != null) return have;
    if (!_persist) return _data = {};
    try {
      final f = await _file();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map<String, dynamic>) return _data = raw;
      }
    } catch (e) {
      debugPrint('sdtv: tmdb list cache unreadable: $e');
    }
    return _data = {};
  }

  /// The cached list and whether it is still fresh; null if never fetched.
  Future<({List<TmdbTitle> titles, bool fresh})?> get(TmdbList list) async {
    final entry = (await _load())[list.id];
    if (entry is! Map) return null;
    final at = entry['at'];
    final items = entry['items'];
    if (at is! int || items is! List) return null;
    final age = _clock().difference(DateTime.fromMillisecondsSinceEpoch(at));
    return (
      titles: [
        for (final i in items)
          if (i is Map<String, dynamic>) TmdbTitle.fromJson(i),
      ],
      fresh: !age.isNegative && age < keep,
    );
  }

  Future<void> put(TmdbList list, List<TmdbTitle> titles) async {
    final data = await _load();
    data[list.id] = {
      'at': _clock().millisecondsSinceEpoch,
      'items': [for (final t in titles) t.toJson()],
    };
    if (!_persist) return;
    try {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(data));
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('sdtv: tmdb list cache not saved: $e');
    }
  }

  /// A new key: everything is fetched again.
  Future<void> clear() async {
    final data = await _load();
    data.clear();
    if (!_persist) return;
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
