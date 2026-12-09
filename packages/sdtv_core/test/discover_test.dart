import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sdtv_core/sdtv_core.dart';
import 'package:test/test.dart';

VodItem _m(int id, String name, {String tmdb = ''}) =>
    VodItem(streamId: id, name: name, categoryId: '1', tmdbId: tmdb);

TmdbTitle _t(String title, {int year = 0, String id = '1', String orig = ''}) =>
    TmdbTitle(
      tmdbId: id,
      title: title,
      originalTitle: orig,
      year: year,
      series: false,
    );

void main() {
  group('normalizeTitle', () {
    final n = CatalogMatcher.normalizeTitle;
    test('drops provider tags, years and punctuation', () {
      expect(n('EN - The Batman (2022)'), 'batman');
      expect(n('|EN| Spider-Man: No Way Home [4K]'), 'spider man no way home');
      expect(n('4K - Dune: Part Two (2024) HD'), 'dune part two');
      expect(n("Ocean's Eleven"), 'oceans eleven');
      expect(n('Fast & Furious'), 'fast and furious');
      expect(n('Amélie'), 'amélie');
    });
    test('keeps numbers that are part of the title', () {
      expect(n('Blade Runner 2049'), 'blade runner 2049');
      expect(n('300: Rise of an Empire'), '300 rise of an empire');
    });
  });

  group('CatalogMatcher', () {
    test('TMDB id first, then title and year', () {
      final m = CatalogMatcher(
        movies: [
          _m(1, 'Something Else', tmdb: '550'),
          _m(2, 'EN - Fight Club (1999)'),
        ],
        shows: const [],
      );
      expect(m.movie(_t('Fight Club', year: 1999, id: '550'))?.streamId, 1);
      expect(m.movie(_t('Fight Club', year: 1999, id: '9'))?.streamId, 2);
    });

    test('a remake with another year is not a match', () {
      final m = CatalogMatcher(
        movies: [_m(1, 'Dune (1984)'), _m(2, 'Dune (2021)')],
        shows: const [],
      );
      expect(m.movie(_t('Dune', year: 2021))?.streamId, 2);
      expect(m.movie(_t('Dune', year: 2021, id: '7'))?.streamId, 2);
      expect(m.movie(_t('Dune', year: 1999)), isNull);
      // One year off is still the same film.
      expect(m.movie(_t('Dune', year: 2022))?.streamId, 2);
    });

    test('no year in the name: matched by title; original title too', () {
      final m = CatalogMatcher(
        movies: [_m(1, 'Amélie'), _m(2, 'Parasite')],
        shows: [
          const SeriesItem(
            seriesId: 5,
            name: 'Severance',
            categoryId: '2',
            releaseDate: '2022-02-18',
          ),
        ],
      );
      expect(m.movie(_t('Parasite', year: 2019))?.streamId, 2);
      expect(
        m.movie(_t("Amelie's World", year: 2001, orig: 'Amélie'))?.streamId,
        1,
      );
      final show = m.show(
        const TmdbTitle(
          tmdbId: '1',
          title: 'Severance',
          year: 2022,
          series: true,
        ),
      );
      expect(show?.seriesId, 5);
      expect(m.movie(_t('Not On The Panel')), isNull);
    });
  });

  test('provider lists carry tmdb ids', () {
    expect(VodItem.fromJson({'stream_id': 1, 'tmdb': '603'}).tmdbId, '603');
    expect(
      SeriesItem.fromJson({'series_id': 1, 'tmdb_id': 1399}).tmdbId,
      '1399',
    );
    expect(VodItem.fromJson({'stream_id': 1, 'tmdb': 0}).tmdbId, '');
  });

  test('tmdbList reads a page; the key stays out of errors', () async {
    late Uri asked;
    final client = RatingsClient(
      omdbKey: '',
      tmdbKey: 'secretkey',
      httpClient: MockClient((req) async {
        asked = req.url;
        return http.Response(
          jsonEncode({
            'results': [
              {'id': 1, 'name': 'Severance', 'first_air_date': '2022-02-18'},
              {'id': 2, 'name': ''},
            ],
          }),
          200,
        );
      }),
    );
    final page = await client.tmdbList(TmdbList.trendingShows, page: 2);
    expect(asked.path, '/3/trending/tv/week');
    expect(asked.queryParameters['page'], '2');
    expect(page.single.title, 'Severance');
    expect(page.single.year, 2022);
    expect(page.single.series, isTrue);

    final down = RatingsClient(
      omdbKey: '',
      tmdbKey: 'secretkey',
      httpClient: MockClient(
        (_) async => throw http.ClientException(
          'boom',
          Uri.parse('https://api.themoviedb.org/3/x?api_key=secretkey'),
        ),
      ),
    );
    await expectLater(
      down.tmdbList(TmdbList.popularMovies),
      throwsA(
        isA<RatingsException>().having(
          (e) => '$e',
          'text',
          isNot(contains('secretkey')),
        ),
      ),
    );
  });

  test('search text and the right search hit', () {
    expect(
      CatalogMatcher.searchText('EN - The Batman (2022) 4K'),
      'The Batman',
    );
    expect(CatalogMatcher.searchText('Blade Runner 2049'), 'Blade Runner 2049');
    final hits = [
      _t('The Batman', year: 1989, id: '268'),
      _t('The Batman', year: 2022, id: '414906'),
    ];
    expect(
      CatalogMatcher.bestSearchHit(
        hits,
        'EN - The Batman (2022)',
        year: 2022,
      )?.tmdbId,
      '414906',
    );
    expect(CatalogMatcher.bestSearchHit(hits, 'Batman Begins'), isNull);
  });

  test('recommendations and search ask the right TMDB paths', () async {
    final asked = <Uri>[];
    final client = RatingsClient(
      omdbKey: '',
      tmdbKey: 'k',
      httpClient: MockClient((req) async {
        asked.add(req.url);
        return http.Response(
          jsonEncode({
            'results': [
              {'id': 9, 'title': 'Heat', 'release_date': '1995-12-15'},
            ],
          }),
          200,
        );
      }),
    );
    final recs = await client.tmdbRecommendations('949', series: false);
    expect(recs.single.title, 'Heat');
    await client.tmdbSearch('Severance', series: true, year: 2022);
    expect(asked[0].path, '/3/movie/949/recommendations');
    expect(asked[1].path, '/3/search/tv');
    expect(asked[1].queryParameters['query'], 'Severance');
    expect(asked[1].queryParameters['first_air_date_year'], '2022');
  });

  test('build (off the UI isolate) matches like the constructor', () async {
    final movies = [_m(1, 'EN - Dune (2021)'), _m(2, 'Heat', tmdb: '949')];
    final shows = [
      const SeriesItem(
        seriesId: 5,
        name: 'Severance',
        categoryId: '2',
        releaseDate: '2022-02-18',
      ),
    ];
    final m = await CatalogMatcher.build(movies: movies, shows: shows);
    expect(m.movie(_t('Dune', year: 2021))?.streamId, 1);
    expect(m.movie(_t('Dune', year: 1984)), isNull);
    expect(m.movie(_t('Whatever', id: '949'))?.streamId, 2);
    expect(
      m
          .show(
            const TmdbTitle(
              tmdbId: '1',
              title: 'Severance',
              year: 2022,
              series: true,
            ),
          )
          ?.seriesId,
      5,
    );
    expect(
      m.show(
        const TmdbTitle(
          tmdbId: '1',
          title: 'Severance',
          year: 2010,
          series: true,
        ),
      ),
      isNull,
    );
  });

  test('SeriesItem JSON round trip', () {
    const s = SeriesItem(
      seriesId: 7,
      name: 'Show',
      categoryId: '2',
      releaseDate: '2020',
      lastModified: 99,
      tmdbId: '123',
    );
    final back = SeriesItem.fromJson(s.toJson());
    expect(back.seriesId, 7);
    expect(back.lastModified, 99);
    expect(back.tmdbId, '123');
    expect(back.releaseDate, '2020');
  });
}
