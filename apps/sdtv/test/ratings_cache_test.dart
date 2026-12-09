import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/ratings_cache.dart';
import 'package:sdtv_core/sdtv_core.dart';

void main() {
  test('key: IMDb id, else TMDB id, else type + title + year', () {
    expect(
      RatingsCache.keyFor(
        const VodInfo(title: 'X', imdbId: 'tt1', tmdbId: '5'),
        series: false,
      ),
      'tt1',
    );
    expect(
      RatingsCache.keyFor(const VodInfo(title: 'X', tmdbId: '5'), series: true),
      'tv:tmdb:5',
    );
    expect(
      RatingsCache.keyFor(
        const VodInfo(title: 'Holiday Touchdown (2026)'),
        series: false,
      ),
      'movie:holiday touchdown|2026',
    );
  });

  test('hits keep 14 days, misses 3; survives a restart', () async {
    final dir = await Directory.systemTemp.createTemp('sdtv_ratings');
    addTearDown(() => dir.delete(recursive: true));
    var now = DateTime(2026, 12, 1);
    RatingsCache open() => RatingsCache(root: dir, clock: () => now);

    final c = open();
    await c.put('tt1', const TitleRatings(imdb: '7.0'));
    await c.put('tt2', null);

    final again = open();
    expect((await again.get('tt1'))!.ratings!.imdb, '7.0');
    expect(await again.get('tt2'), isNotNull); // remembered miss
    expect((await again.get('tt2'))!.ratings, isNull);

    now = now.add(const Duration(days: 4));
    expect(await again.get('tt2'), isNull); // miss expired
    expect(await again.get('tt1'), isNotNull);

    now = now.add(const Duration(days: 11));
    expect(await again.get('tt1'), isNull); // hit expired
  });

  test('a new key forgets misses only', () async {
    final c = RatingsCache.memory();
    await c.put('tt1', const TitleRatings(imdb: '7.0'));
    await c.put('tt2', null);
    await c.forgetMisses();
    expect(await c.get('tt1'), isNotNull);
    expect(await c.get('tt2'), isNull);
  });
}
