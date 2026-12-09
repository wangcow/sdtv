import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/catalog_disk_cache.dart';
import 'package:sdtv_core/sdtv_core.dart';

void main() {
  test('saved lists come back after a restart; unchanged saves skip', () async {
    final dir = await Directory.systemTemp.createTemp('sdtv_catalog');
    addTearDown(() => dir.delete(recursive: true));
    const cats = [MediaCategory(categoryId: '10', categoryName: 'Action')];
    const movies = [
      VodItem(streamId: 1, name: 'Heat', categoryId: '10', added: 5),
      VodItem(streamId: 2, name: 'Ronin', categoryId: '10', tmdbId: '8195'),
    ];
    const scope = 'http://panel.example:8080|user';

    expect(
      await CatalogDiskCache(root: dir).saveMovies(scope, cats, movies),
      isTrue,
    );
    // No server or username in the file names.
    for (final f in dir.listSync()) {
      expect(f.path, isNot(contains('panel')));
    }

    final next = CatalogDiskCache(root: dir); // next launch
    final saved = await next.loadMovies(scope);
    expect(saved!.categories.single.categoryName, 'Action');
    expect([for (final m in saved.items) m.name], ['Heat', 'Ronin']);
    expect(saved.items[0].added, 5);
    expect(saved.items[1].tmdbId, '8195');
    expect(await next.loadShows(scope), isNull);
    expect(await next.loadMovies('other'), isNull);

    // The panel sent the same: nothing to redo.
    expect(await next.saveMovies(scope, cats, movies), isFalse);
    expect(
      await next.saveMovies(scope, cats, [
        ...movies,
        const VodItem(streamId: 3, name: 'Thief', categoryId: '10'),
      ]),
      isTrue,
    );
    expect(
      (await CatalogDiskCache(root: dir).loadMovies(scope))!.items,
      hasLength(3),
    );
  });
}
