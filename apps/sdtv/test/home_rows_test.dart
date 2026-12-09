import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/state/home_rows.dart';
import 'package:sdtv_core/sdtv_core.dart';

VodItem _m(int id, {int added = 0, int dur = 6000}) => VodItem(
  streamId: id,
  name: 'Movie $id',
  categoryId: '10',
  added: added,
  durationSecs: dur,
);

SeriesItem _s(int id, {int modified = 0}) => SeriesItem(
  seriesId: id,
  name: 'Show $id',
  categoryId: '20',
  lastModified: modified,
);

List<String> _keys(HomeRow r) => [for (final i in r.items) i.key];

void main() {
  test('empty library and no dates: only nothing', () {
    final rows = buildHomeRows(
      movies: [_m(1), _m(2)],
      shows: [_s(1)],
      favoriteChannels: const [],
      library: UserLibrary.empty,
      watchedKeys: const {},
    );
    expect(rows, isEmpty);
  });

  test('continue watching: newest first; watched left out', () {
    final lib = UserLibrary(
      progressSeconds: const {
        'v:1': 600, // part-way, older
        'v:2': 1500, // duration 148 is minutes: 25 min in, not finished
        'v:3': 900, // part-way, newer
        'v:4': 10, // barely started
        'v:5': 1200, // watched already
      },
      progressUpdatedAt: const {'v:1': 100, 'v:2': 50, 'v:3': 300, 'v:5': 400},
      seriesResume: const {
        '7': {'episodeId': 'e1', 'season': '2', 'episodeNum': '5'},
      },
      seriesResumeUpdatedAt: const {'7': 200},
    );
    final rows = buildHomeRows(
      movies: [for (var i = 1; i <= 5; i++) _m(i, dur: i == 2 ? 148 : 6000)],
      shows: [_s(7)],
      favoriteChannels: const [],
      library: lib,
      watchedKeys: const {'v:5'},
    );
    final cont = rows.firstWhere((r) => r.id == 'continue');
    expect(_keys(cont), ['v:3', 's:7', 'v:1', 'v:2']);
    expect((cont.items[3] as HomeMovie).progress, closeTo(1500 / 8880, 0.001));
    expect((cont.items[1] as HomeShow).next, 'S2 · E5');
    expect((cont.items[0] as HomeMovie).progress, closeTo(0.15, 0.001));
  });

  test('recently added by provider date; favorites in star order', () {
    final lib = UserLibrary(favorites: const ['s:9', 'v:2', 'ch1', 'v:99']);
    final rows = buildHomeRows(
      movies: [_m(1, added: 50), _m(2, added: 300), _m(3, added: 100)],
      shows: [_s(8, modified: 10), _s(9, modified: 20)],
      favoriteChannels: const [
        LiveChannel(streamId: 1, name: 'AMC', categoryId: 'x'),
      ],
      library: lib,
      watchedKeys: const {},
    );
    expect(
      [for (final r in rows) r.id],
      ['channels', 'new_movies', 'new_shows', 'favorites'],
    );
    expect(_keys(rows[1]), ['v:2', 'v:3', 'v:1']);
    expect(_keys(rows[2]), ['s:9', 's:8']);
    // Unknown keys (v:99) and channels are not in the titles row.
    expect(_keys(rows[3]), ['s:9', 'v:2']);
  });

  test('rows stop at $kHomeRowMax', () {
    final rows = buildHomeRows(
      movies: [for (var i = 1; i <= 50; i++) _m(i, added: i)],
      shows: const [],
      favoriteChannels: const [],
      library: UserLibrary.empty,
      watchedKeys: const {},
    );
    expect(rows.single.items, hasLength(kHomeRowMax));
  });

  test('TMDB rows: provider titles only, TMDB order, no repeats', () {
    TmdbTitle t(String id, String title, {bool series = false}) =>
        TmdbTitle(tmdbId: id, title: title, series: series);
    final movies = [for (var i = 1; i <= 5; i++) _m(i)];
    final shows = [_s(1), _s(2)];
    final rows = buildDiscoverRows({
      TmdbList.trendingMovies: [
        t('a', 'Movie 3'),
        t('b', 'Nope'),
        t('c', 'Movie 1'),
        t('d', 'Movie 2'),
        t('e', 'Movie 3'),
      ],
      // Popular: Movie 1 is already trending, so only 2 left: too few.
      TmdbList.popularMovies: [t('c', 'Movie 1'), t('f', 'Movie 4')],
      TmdbList.trendingShows: [t('g', 'Show 1', series: true)],
    }, CatalogMatcher(movies: movies, shows: shows));
    expect([for (final r in rows) r.id], ['trending_movies']);
    expect(_keys(rows.single), ['v:3', 'v:1', 'v:2']);
  });

  test('Because you watched: after trending, before popular', () {
    TmdbTitle t(String id, String title) =>
        TmdbTitle(tmdbId: id, title: title, series: false);
    final movies = [for (var i = 1; i <= 6; i++) _m(i)];
    final rows = buildDiscoverRows(
      {
        TmdbList.trendingMovies: [
          t('1', 'Movie 1'),
          t('2', 'Movie 2'),
          t('3', 'Movie 3'),
        ],
        TmdbList.popularMovies: [
          t('1', 'Movie 1'),
          t('4', 'Movie 4'),
          t('5', 'Movie 5'),
          t('6', 'Movie 6'),
        ],
      },
      CatalogMatcher(movies: movies, shows: const []),
      because: [
        BecauseList(
          seed: t('9', 'Movie 6'),
          seedKey: 'v:6',
          recommendations: [
            t('6', 'Movie 6'), // the seed itself
            t('5', 'Movie 5'), // finished already
            t('2', 'Movie 2'), // in trending: fine here
            t('3', 'Movie 3'),
            t('4', 'Movie 4'),
          ],
        ),
      ],
      watchedKeys: const {'v:5'},
    );
    expect(
      [for (final r in rows) r.title],
      [
        'Trending movies this week',
        'Because you watched Movie 6',
        'Popular movies',
      ],
    );
    expect(_keys(rows[1]), ['v:2', 'v:3', 'v:4']);
    // Popular skips trending's Movie 1 only.
    expect(_keys(rows[2]), ['v:4', 'v:5', 'v:6']);
  });
}
