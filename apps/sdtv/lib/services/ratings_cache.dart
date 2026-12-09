import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sdtv_core/sdtv_core.dart';

/// Ratings looked up on OMDb, kept on disk (`~/.cache/sdtv/ratings.json`) so
/// a title page opens with its scores and the daily OMDb limit lasts.
///
/// A hit is kept [keepHit]; "not on OMDb" is remembered for [keepMiss] so a
/// title OMDb doesn't know isn't asked about on every visit.
class RatingsCache {
  RatingsCache({Directory? root, DateTime Function()? clock})
    : _root = root,
      _clock = clock ?? DateTime.now,
      _persist = true;

  /// Kept in memory only (widget tests: no file I/O on the fake clock).
  RatingsCache.memory({DateTime Function()? clock})
    : _root = null,
      _clock = clock ?? DateTime.now,
      _persist = false;

  final bool _persist;

  static const keepHit = Duration(days: 14);
  static const keepMiss = Duration(days: 3);
  static const maxEntries = 5000;

  final Directory? _root;
  final DateTime Function() _clock;
  Map<String, Map<String, dynamic>>? _entries;

  /// Cache key: the IMDb id, else the TMDB id, else type + title + year.
  static String keyFor(VodInfo info, {required bool series}) {
    if (info.imdbId.isNotEmpty) return info.imdbId;
    final type = series ? 'tv' : 'movie';
    if (info.tmdbId.isNotEmpty) return '$type:tmdb:${info.tmdbId}';
    return '$type:${info.bareTitle.toLowerCase()}|${info.year}';
  }

  Future<File> _file() async {
    final root = _root;
    if (root != null) {
      await root.create(recursive: true);
      return File('${root.path}/ratings.json');
    }
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final xdg = Platform.environment['XDG_CACHE_HOME'];
    final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.cache';
    final dir = await Directory('$base/sdtv').create(recursive: true);
    return File('${dir.path}/ratings.json');
  }

  Future<Map<String, Map<String, dynamic>>> _load() async {
    final have = _entries;
    if (have != null) return have;
    final out = <String, Map<String, dynamic>>{};
    if (!_persist) return _entries = out;
    try {
      final f = await _file();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map) {
          for (final e in raw.entries) {
            if (e.value is Map) {
              out['${e.key}'] = Map<String, dynamic>.from(e.value as Map);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('sdtv: ratings cache unreadable: $e');
    }
    return _entries = out;
  }

  /// Fresh cached result for [key]: ratings, or [TitleRatings] `const ()`
  /// with `isEmpty` for a remembered miss. Null when unknown or stale.
  Future<({TitleRatings? ratings})?> get(String key) async {
    final e = (await _load())[key];
    if (e == null) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(
      (e['at'] as num?)?.toInt() ?? 0,
    );
    final r = e['r'];
    final keep = r == null ? keepMiss : keepHit;
    if (_clock().difference(at) > keep) return null;
    return (
      ratings: r is Map
          ? TitleRatings.fromJson(Map<String, dynamic>.from(r))
          : null,
    );
  }

  /// Remember [ratings] for [key] (null: OMDb doesn't know the title).
  Future<void> put(String key, TitleRatings? ratings) async {
    final entries = await _load();
    entries[key] = {
      'at': _clock().millisecondsSinceEpoch,
      'r': ratings?.toJson(),
    };
    if (entries.length > maxEntries) {
      final oldest = entries.entries.toList()
        ..sort(
          (a, b) => ((a.value['at'] as num?) ?? 0).compareTo(
            (b.value['at'] as num?) ?? 0,
          ),
        );
      for (final e in oldest.take(entries.length - maxEntries)) {
        entries.remove(e.key);
      }
    }
    if (!_persist) return;
    try {
      final f = await _file();
      final tmp = File('${f.path}.part');
      await tmp.writeAsString(jsonEncode(entries));
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('sdtv: ratings cache write failed: $e');
    }
  }

  /// Forget remembered misses (a new key may find what the old one didn't).
  Future<void> forgetMisses() async {
    final entries = await _load();
    entries.removeWhere((_, v) => v['r'] == null);
  }
}
