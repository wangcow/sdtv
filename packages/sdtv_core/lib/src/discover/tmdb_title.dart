/// TMDB lists shown as Home rows.
enum TmdbList {
  trendingMovies('trending_movies', 'trending/movie/week', false),
  trendingShows('trending_shows', 'trending/tv/week', true),
  popularMovies('popular_movies', 'movie/popular', false),
  popularShows('popular_shows', 'tv/popular', true);

  const TmdbList(this.id, this.path, this.series);

  /// Stable id (cache key, Home row id).
  final String id;

  /// Path under `https://api.themoviedb.org/3/`.
  final String path;
  final bool series;
}

/// One movie or show from a TMDB list.
class TmdbTitle {
  const TmdbTitle({
    required this.tmdbId,
    required this.title,
    this.originalTitle = '',
    this.year = 0,
    required this.series,
  });

  final String tmdbId;
  final String title;
  final String originalTitle;
  final int year;
  final bool series;

  /// From a TMDB list result (movie: `title`, `release_date`; TV: `name`,
  /// `first_air_date`).
  factory TmdbTitle.fromTmdb(Map<String, dynamic> j, {required bool series}) {
    final date = '${(series ? j['first_air_date'] : j['release_date']) ?? ''}';
    return TmdbTitle(
      tmdbId: '${j['id'] ?? ''}',
      title: '${(series ? j['name'] : j['title']) ?? ''}'.trim(),
      originalTitle:
          '${(series ? j['original_name'] : j['original_title']) ?? ''}'.trim(),
      year: date.length >= 4 ? int.tryParse(date.substring(0, 4)) ?? 0 : 0,
      series: series,
    );
  }

  Map<String, Object> toJson() => {
    'id': tmdbId,
    't': title,
    'o': originalTitle,
    'y': year,
    's': series,
  };

  factory TmdbTitle.fromJson(Map<String, dynamic> j) => TmdbTitle(
    tmdbId: '${j['id'] ?? ''}',
    title: '${j['t'] ?? ''}',
    originalTitle: '${j['o'] ?? ''}',
    year: j['y'] is int ? j['y'] as int : 0,
    series: j['s'] == true,
  );
}
