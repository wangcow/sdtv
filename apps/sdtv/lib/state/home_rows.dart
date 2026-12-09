import 'package:sdtv_core/sdtv_core.dart';

import '../services/vod_progress.dart';

/// One title or channel on the Home tab.
sealed class HomeItem {
  const HomeItem();

  /// Stable id, so the cursor can follow an item when rows change.
  String get key;
}

class HomeMovie extends HomeItem {
  const HomeMovie(this.movie, {this.progress = 0});

  final VodItem movie;

  /// 0–1 of the way through (Continue watching); 0 hides the bar.
  final double progress;

  @override
  String get key => movie.favoriteKey;
}

class HomeShow extends HomeItem {
  const HomeShow(this.show, {this.next = ''});

  final SeriesItem show;

  /// "S2 · E5" where you left off (Continue watching), else empty.
  final String next;

  @override
  String get key => show.favoriteKey;
}

class HomeChannel extends HomeItem {
  const HomeChannel(this.channel);

  final LiveChannel channel;

  @override
  String get key => channel.favoriteKey;
}

class HomeRow {
  const HomeRow(this.id, this.title, this.items);

  final String id;
  final String title;
  final List<HomeItem> items;
}

/// Most items in a row.
const kHomeRowMax = 20;

/// The Home tab's rows, from what sdtv already has: no outside service.
///
/// - Continue watching: movies part-way through, shows with a next episode,
///   most recent first.
/// - Favorite channels, in star order.
/// - [discover]: TMDB trending / popular rows ([buildDiscoverRows]).
/// - Recently added movies / shows: by the provider's `added` /
///   `last_modified`; skipped when the provider sends neither.
/// - Favorite movies & shows, in star order.
///
/// Empty rows are left out.
List<HomeRow> buildHomeRows({
  required List<VodItem> movies,
  required List<SeriesItem> shows,
  required List<LiveChannel> favoriteChannels,
  required UserLibrary library,
  required Set<String> watchedKeys,
  List<HomeRow> discover = const [],
}) {
  final rows = <HomeRow>[];
  final movieByKey = {for (final m in movies) m.favoriteKey: m};
  final showById = {for (final s in shows) '${s.seriesId}': s};

  // —— Continue watching ——
  final resume = <({int at, HomeItem item})>[];
  for (final e in library.progressSeconds.entries) {
    final m = movieByKey[e.key];
    // A finished movie is saved as watched (and its spot cleared), so the
    // watched flag decides; the provider's duration is often in minutes
    // and can't.
    if (m == null ||
        e.value <= kVodResumeMinSeconds ||
        watchedKeys.contains(e.key)) {
      continue;
    }
    resume.add((
      at: library.progressUpdatedAt[e.key] ?? 0,
      item: HomeMovie(m, progress: _progress(e.value, m.durationSecs)),
    ));
  }
  for (final e in library.seriesResume.entries) {
    final s = showById[e.key];
    if (s == null || watchedKeys.contains(s.favoriteKey)) continue;
    final season = e.value['season'] ?? '';
    final ep = e.value['episodeNum'] ?? '';
    resume.add((
      at: library.seriesResumeUpdatedAt[e.key] ?? 0,
      item: HomeShow(
        s,
        next: season.isEmpty || ep.isEmpty ? '' : 'S$season · E$ep',
      ),
    ));
  }
  resume.sort((a, b) => b.at.compareTo(a.at));
  _add(rows, 'continue', 'Continue watching', [for (final r in resume) r.item]);

  // —— Favorite channels ——
  _add(rows, 'channels', 'Favorite channels', [
    for (final c in favoriteChannels) HomeChannel(c),
  ]);

  // —— TMDB trending / popular (only titles the provider has) ——
  rows.addAll(discover);

  // —— Recently added ——
  final newMovies = movies.where((m) => m.added > 0).toList()
    ..sort((a, b) => b.added.compareTo(a.added));
  _add(rows, 'new_movies', 'Recently added movies', [
    for (final m in newMovies.take(kHomeRowMax)) HomeMovie(m),
  ]);
  final newShows = shows.where((s) => s.lastModified > 0).toList()
    ..sort((a, b) => b.lastModified.compareTo(a.lastModified));
  _add(rows, 'new_shows', 'New episodes & shows', [
    for (final s in newShows.take(kHomeRowMax)) HomeShow(s),
  ]);

  // —— Favorites ——
  final favs = <HomeItem>[];
  for (final k in library.favorites) {
    if (UserLibrary.isVodFavoriteKey(k)) {
      final m = movieByKey[k];
      if (m != null) favs.add(HomeMovie(m));
    } else if (UserLibrary.isSeriesFavoriteKey(k)) {
      final s = showById[k.substring(2)];
      if (s != null) favs.add(HomeShow(s));
    }
  }
  _add(rows, 'favorites', 'Your movies & shows', favs);

  return rows;
}

void _add(List<HomeRow> rows, String id, String title, List<HomeItem> items) {
  if (items.isEmpty) return;
  rows.add(HomeRow(id, title, items.take(kHomeRowMax).toList()));
}

/// Fewest matches for a TMDB row to show (one or two titles isn't
/// "trending", it's a coincidence).
const kDiscoverRowMin = 3;

const _discoverTitles = {
  TmdbList.trendingMovies: 'Trending movies this week',
  TmdbList.trendingShows: 'Trending shows this week',
  TmdbList.popularMovies: 'Popular movies',
  TmdbList.popularShows: 'Popular shows',
};

/// "Because you watched [seed]": TMDB's recommendations for a title
/// watched lately. [seedKey] is its own favorite key (left out of the row).
class BecauseList {
  const BecauseList({
    required this.seed,
    required this.seedKey,
    required this.recommendations,
  });

  final TmdbTitle seed;
  final String seedKey;
  final List<TmdbTitle> recommendations;
}

/// TMDB lists turned into Home rows of the provider's own titles, in TMDB's
/// order: trending, then "Because you watched" ([because]), then popular.
/// Popular leaves out what trending shows. "Because you watched" keeps its
/// whole list (it's about that title) but leaves out the title itself and
/// [watchedKeys] (finished titles).
List<HomeRow> buildDiscoverRows(
  Map<TmdbList, List<TmdbTitle>> lists,
  CatalogMatcher matcher, {
  List<BecauseList> because = const [],
  Set<String> watchedKeys = const {},
}) {
  final rows = <HomeRow>[];
  final shown = <String>{};
  void addRow(
    String id,
    String title,
    List<TmdbTitle> titles, {
    required bool series,
    Set<String> skip = const {},
    bool personal = false,
  }) {
    final items = <HomeItem>[];
    final inRow = <String>{};
    for (final t in titles) {
      final HomeItem? item = series
          ? switch (matcher.show(t)) {
              final SeriesItem s => HomeShow(s),
              null => null,
            }
          : switch (matcher.movie(t)) {
              final VodItem m => HomeMovie(m),
              null => null,
            };
      if (item == null ||
          (!personal && shown.contains(item.key)) ||
          skip.contains(item.key) ||
          !inRow.add(item.key)) {
        continue;
      }
      items.add(item);
      if (items.length == kHomeRowMax) break;
    }
    if (items.length < kDiscoverRowMin) return;
    if (!personal) shown.addAll(inRow);
    rows.add(HomeRow(id, title, items));
  }

  void addList(TmdbList list) {
    final titles = lists[list];
    if (titles == null) return;
    addRow(list.id, _discoverTitles[list]!, titles, series: list.series);
  }

  addList(TmdbList.trendingMovies);
  addList(TmdbList.trendingShows);
  for (final b in because) {
    addRow(
      'because:${b.seedKey}',
      'Because you watched ${b.seed.title}',
      b.recommendations,
      series: b.seed.series,
      skip: {b.seedKey, ...watchedKeys},
      personal: true,
    );
  }
  addList(TmdbList.popularMovies);
  addList(TmdbList.popularShows);
  return rows;
}

/// How far through for the poster bar. Providers' durations are often in
/// minutes (no film runs under 8 minutes, so a small number is minutes);
/// unknown shows a sliver.
double _progress(int position, int duration) {
  if (duration <= 0) return 0.15;
  final secs = duration <= 500 ? duration * 60 : duration;
  return (position / secs).clamp(0.02, 0.98);
}
