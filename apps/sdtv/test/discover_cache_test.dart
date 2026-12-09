import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/discover_cache.dart';
import 'package:sdtv_core/sdtv_core.dart';

void main() {
  test('lists survive a restart and go stale after 12h', () async {
    final dir = await Directory.systemTemp.createTemp('sdtv_discover');
    addTearDown(() => dir.delete(recursive: true));
    var now = DateTime(2026, 12, 9, 8);
    const title = TmdbTitle(
      tmdbId: '603',
      title: 'The Matrix',
      year: 1999,
      series: false,
    );

    await DiscoverCache(
      root: dir,
      clock: () => now,
    ).put(TmdbList.trendingMovies, [title]);

    final again = DiscoverCache(root: dir, clock: () => now);
    var hit = await again.get(TmdbList.trendingMovies);
    expect(hit!.fresh, isTrue);
    expect(hit.titles.single.title, 'The Matrix');
    expect(hit.titles.single.year, 1999);
    expect(await again.get(TmdbList.popularShows), isNull);

    now = now.add(const Duration(hours: 13));
    hit = await again.get(TmdbList.trendingMovies);
    expect(hit!.fresh, isFalse);
    expect(hit.titles, hasLength(1)); // still there if TMDB is down

    await again.clear();
    expect(await again.get(TmdbList.trendingMovies), isNull);
  });

  test(
    'a title not on TMDB is asked again after 3 days; a hit is kept',
    () async {
      var now = DateTime(2026, 12, 9);
      final cache = DiscoverCache.memory(clock: () => now);
      const hit = TmdbTitle(tmdbId: '77', title: 'Heat', series: false);
      await cache.putSeed('seed:movie:heat|1995', hit);
      await cache.putSeed('seed:movie:nope|0', null);
      expect((await cache.seed('seed:movie:heat|1995'))!.title!.tmdbId, '77');
      final miss = await cache.seed('seed:movie:nope|0');
      expect(miss, isNotNull);
      expect(miss!.title, isNull);

      now = now.add(const Duration(days: 4));
      expect(await cache.seed('seed:movie:nope|0'), isNull);
      expect(await cache.seed('seed:movie:heat|1995'), isNotNull);
    },
  );
}
