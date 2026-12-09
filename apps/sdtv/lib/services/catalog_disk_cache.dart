import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:sdtv_core/sdtv_core.dart';

import 'epg_disk_cache.dart';

enum CatalogKind { movies, shows }

/// The provider's movie / show lists on disk, one file per provider and
/// kind, so Home and the poster grids fill in at launch instead of waiting
/// for the panel (a big panel sends tens of MB). The fresh lists replace
/// them when they arrive. Disposable: losing it only costs a refetch.
class CatalogDiskCache {
  CatalogDiskCache({Directory? root}) : _root = root, _persist = true;

  /// In memory only (widget tests: no file I/O on the fake clock).
  CatalogDiskCache.memory() : _root = null, _persist = false;

  static const _version = 1;

  final Directory? _root;
  final bool _persist;
  final _memory = <String, String>{};

  /// Hash of what is on disk per file, so an unchanged refetch is skipped.
  final _hashes = <String, int>{};

  Future<File> _file(String scope, CatalogKind kind) async {
    final injected = _root;
    final Directory dir;
    if (injected != null) {
      dir = await injected.create(recursive: true);
    } else {
      final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
      final xdg = Platform.environment['XDG_CACHE_HOME'];
      final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.cache';
      dir = await Directory('$base/sdtv/catalog').create(recursive: true);
    }
    // Hashed like the guide: no server URL or username in file names.
    final name = EpgDiskCache.fileNameFor(
      scope,
    ).replaceFirst('guide_', '${kind.name}_');
    return File('${dir.path}/$name');
  }

  String _id(String scope, CatalogKind kind) => '${kind.name}|$scope';

  Future<String?> _read(String scope, CatalogKind kind) async {
    if (!_persist) return _memory[_id(scope, kind)];
    final f = await _file(scope, kind);
    return await f.exists() ? f.readAsString() : null;
  }

  /// Saved movies for [scope], or null.
  Future<({List<MediaCategory> categories, List<VodItem> items})?> loadMovies(
    String scope,
  ) async {
    final r = await _load(scope, CatalogKind.movies, VodItem.fromJson);
    return r == null ? null : (categories: r.$1, items: r.$2);
  }

  /// Saved shows for [scope], or null.
  Future<({List<MediaCategory> categories, List<SeriesItem> items})?> loadShows(
    String scope,
  ) async {
    final r = await _load(scope, CatalogKind.shows, SeriesItem.fromJson);
    return r == null ? null : (categories: r.$1, items: r.$2);
  }

  Future<(List<MediaCategory>, List<T>)?> _load<T>(
    String scope,
    CatalogKind kind,
    T Function(Map<String, dynamic>) item,
  ) async {
    if (scope.isEmpty) return null;
    try {
      final text = await _read(scope, kind);
      if (text == null) return null;
      final out = await _run(() {
        final j = jsonDecode(text);
        if (j is! Map || j['v'] != _version) return null;
        return (
          [
            for (final c in j['categories'] as List)
              MediaCategory.fromJson(Map<String, dynamic>.from(c as Map)),
          ],
          [
            for (final i in j['items'] as List)
              item(Map<String, dynamic>.from(i as Map)),
          ],
          _hash(text),
        );
      });
      if (out == null) return null;
      _hashes[_id(scope, kind)] = out.$3;
      return (out.$1, out.$2);
    } catch (e) {
      debugPrint('sdtv: catalog cache unreadable: $e');
      return null;
    }
  }

  /// Save fresh lists; false when they are the same as the saved ones (the
  /// caller can keep what it shows and skip rebuilding).
  Future<bool> saveMovies(
    String scope,
    List<MediaCategory> categories,
    List<VodItem> items,
  ) => _save(scope, CatalogKind.movies, categories, [
    for (final i in items) i.toJson(),
  ]);

  Future<bool> saveShows(
    String scope,
    List<MediaCategory> categories,
    List<SeriesItem> items,
  ) => _save(scope, CatalogKind.shows, categories, [
    for (final i in items) i.toJson(),
  ]);

  Future<bool> _save(
    String scope,
    CatalogKind kind,
    List<MediaCategory> categories,
    List<Map<String, dynamic>> items,
  ) async {
    if (scope.isEmpty) return true;
    final cats = [for (final c in categories) c.toJson()];
    final (text, hash) = await _run(() {
      final t = jsonEncode({'v': _version, 'categories': cats, 'items': items});
      return (t, _hash(t));
    });
    final id = _id(scope, kind);
    if (_hashes[id] == hash) return false;
    _hashes[id] = hash;
    if (!_persist) {
      _memory[id] = text;
      return true;
    }
    try {
      final f = await _file(scope, kind);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('sdtv: catalog cache not saved: $e');
    }
    return true;
  }

  /// Decode / encode off the UI isolate; in place for [CatalogDiskCache.memory]
  /// (tests: an isolate's reply never lands on the fake clock).
  Future<T> _run<T>(T Function() work) =>
      _persist ? Isolate.run(work) : Future.value(work());

  static int _hash(String s) {
    var h = 0x811c9dc5;
    for (var i = 0; i < s.length; i++) {
      h = 0x3fffffff & ((h ^ s.codeUnitAt(i)) * 16777619);
    }
    return h ^ s.length;
  }
}
