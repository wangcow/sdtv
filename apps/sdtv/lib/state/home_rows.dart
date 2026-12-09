import 'package:sdtv_core/sdtv_core.dart';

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
}) {
  final rows = <HomeRow>[];
  final movieByKey = {for (final m in movies) m.favoriteKey: m};
  final showById = {for (final s in shows) '${s.seriesId}': s};

  // —— Continue watching ——
  final resume = <({int at, HomeItem item})>[];
  for (final e in library.progressSeconds.entries) {
    final m = movieByKey[e.key];
    if (m == null || e.value <= 15 || watchedKeys.contains(e.key)) continue;
    final dur = m.durationSecs;
    // Within the last 5% (or 3 min) is finished, not "continue".
    if (dur > 0 && e.value >= dur - (dur * 0.05).clamp(60, 180)) continue;
    resume.add((
      at: library.progressUpdatedAt[e.key] ?? 0,
      item: HomeMovie(m, progress: dur > 0 ? e.value / dur : 0.15),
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
