import 'dart:convert';

import 'package:http/http.dart' as http;

import '../discover/tmdb_title.dart';

/// Critic and audience scores for one movie or show (from OMDb).
class TitleRatings {
  const TitleRatings({
    this.imdbId = '',
    this.imdb = '',
    this.imdbVotes = '',
    this.rottenTomatoes = '',
    this.metacritic = '',
  });

  final String imdbId;

  /// IMDb user rating out of 10, e.g. `7.4`.
  final String imdb;

  /// e.g. `123,456`.
  final String imdbVotes;

  /// Rotten Tomatoes critics score, e.g. `91%`.
  final String rottenTomatoes;

  /// Metacritic score out of 100, e.g. `70`.
  final String metacritic;

  bool get isEmpty =>
      imdb.isEmpty && rottenTomatoes.isEmpty && metacritic.isEmpty;

  Map<String, String> toJson() => {
    'imdbId': imdbId,
    'imdb': imdb,
    'imdbVotes': imdbVotes,
    'rt': rottenTomatoes,
    'mc': metacritic,
  };

  factory TitleRatings.fromJson(Map<String, dynamic> j) => TitleRatings(
    imdbId: '${j['imdbId'] ?? ''}',
    imdb: '${j['imdb'] ?? ''}',
    imdbVotes: '${j['imdbVotes'] ?? ''}',
    rottenTomatoes: '${j['rt'] ?? ''}',
    metacritic: '${j['mc'] ?? ''}',
  );

  /// From an OMDb title response.
  factory TitleRatings.fromOmdb(Map<String, dynamic> j) {
    String clean(Object? v) {
      final s = '${v ?? ''}'.trim();
      return s == 'N/A' ? '' : s;
    }

    var rt = '';
    var mc = '';
    final list = j['Ratings'];
    if (list is List) {
      for (final r in list) {
        if (r is! Map) continue;
        final source = '${r['Source'] ?? ''}';
        final value = clean(r['Value']);
        if (source == 'Rotten Tomatoes') rt = value;
        if (source == 'Metacritic') mc = value.split('/').first;
      }
    }
    if (mc.isEmpty) mc = clean(j['Metascore']);
    return TitleRatings(
      imdbId: clean(j['imdbID']),
      imdb: clean(j['imdbRating']),
      imdbVotes: clean(j['imdbVotes']),
      rottenTomatoes: rt,
      metacritic: mc,
    );
  }
}

/// Why a lookup could not run (not "title not found", which is null).
enum RatingsProblem {
  /// The OMDb (or TMDB) key was refused.
  badKey,

  /// OMDb's daily request limit is used up.
  limitReached,

  /// Network or server trouble; try again later.
  unavailable,
}

class RatingsException implements Exception {
  const RatingsException(this.problem, [this.detail = '']);

  final RatingsProblem problem;
  final String detail;

  @override
  String toString() =>
      'RatingsException($problem${detail.isEmpty ? '' : ': $detail'})';
}

/// Looks up ratings on OMDb (omdbapi.com), which carries IMDb, Rotten
/// Tomatoes and Metacritic scores.
///
/// Best match first: the provider's IMDb id; else its TMDB id turned into an
/// IMDb id through TMDB (needs [tmdbKey]); else title and year. Keys are the
/// user's own, from Settings.
class RatingsClient {
  RatingsClient({
    required this.omdbKey,
    this.tmdbKey = '',
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 8),
  }) : _http = httpClient ?? http.Client();

  final String omdbKey;
  final String tmdbKey;
  final Duration timeout;
  final http.Client _http;

  static final omdbBase = Uri.parse('https://www.omdbapi.com/');
  static final tmdbBase = Uri.parse('https://api.themoviedb.org/3/');

  void close() => _http.close();

  /// Ratings for a title, or null if OMDb doesn't know it.
  Future<TitleRatings?> lookup({
    required bool series,
    String imdbId = '',
    String tmdbId = '',
    String title = '',
    int year = 0,
  }) async {
    var imdb = imdbId;
    if (imdb.isEmpty && tmdbId.isNotEmpty && tmdbKey.isNotEmpty) {
      imdb = await imdbIdFromTmdb(tmdbId, series: series) ?? '';
    }
    if (imdb.isNotEmpty) {
      return _omdb({'i': imdb});
    }
    final t = title.trim();
    if (t.isEmpty) return null;
    final type = series ? 'series' : 'movie';
    if (year > 0) {
      final hit = await _omdb({'t': t, 'y': '$year', 'type': type});
      if (hit != null) return hit;
    }
    // Providers' years are sometimes a year off; the title alone is next.
    return _omdb({'t': t, 'type': type});
  }

  /// IMDb id for a TMDB movie / TV id, or null if TMDB has none.
  Future<String?> imdbIdFromTmdb(String tmdbId, {required bool series}) async {
    final uri = tmdbBase
        .resolve('${series ? 'tv' : 'movie'}/$tmdbId/external_ids')
        .replace(queryParameters: {'api_key': tmdbKey});
    final json = await _get(uri);
    if (json == null) return null;
    final id = '${json['imdb_id'] ?? ''}';
    return id.startsWith('tt') ? id : null;
  }

  /// One page (20 titles) of a TMDB list; needs [tmdbKey].
  Future<List<TmdbTitle>> tmdbList(TmdbList list, {int page = 1}) =>
      _tmdbResults(list.path, series: list.series, query: {'page': '$page'});

  /// TMDB's "if you liked this" for a movie / show (one page of 20).
  Future<List<TmdbTitle>> tmdbRecommendations(
    String tmdbId, {
    required bool series,
    int page = 1,
  }) => _tmdbResults(
    '${series ? 'tv' : 'movie'}/$tmdbId/recommendations',
    series: series,
    query: {'page': '$page'},
  );

  /// TMDB titles for a search (first page), best match first.
  Future<List<TmdbTitle>> tmdbSearch(
    String query, {
    required bool series,
    int year = 0,
  }) => _tmdbResults(
    series ? 'search/tv' : 'search/movie',
    series: series,
    query: {
      'query': query,
      if (year > 0) (series ? 'first_air_date_year' : 'year'): '$year',
    },
  );

  Future<List<TmdbTitle>> _tmdbResults(
    String path, {
    required bool series,
    Map<String, String> query = const {},
  }) async {
    if (tmdbKey.isEmpty) return const [];
    final uri = tmdbBase
        .resolve(path)
        .replace(queryParameters: {'api_key': tmdbKey, ...query});
    final json = await _get(uri);
    final results = json?['results'];
    if (results is! List) return const [];
    return [
      for (final r in results)
        if (r is Map<String, dynamic>) TmdbTitle.fromTmdb(r, series: series),
    ].where((t) => t.tmdbId.isNotEmpty && t.title.isNotEmpty).toList();
  }

  Future<TitleRatings?> _omdb(Map<String, String> query) async {
    final uri = omdbBase.replace(
      queryParameters: {'apikey': omdbKey, ...query},
    );
    final json = await _get(uri);
    if (json == null) return null;
    if ('${json['Response']}' == 'False') {
      final err = '${json['Error'] ?? ''}';
      final lower = err.toLowerCase();
      if (lower.contains('api key')) {
        throw RatingsException(RatingsProblem.badKey, err);
      }
      if (lower.contains('limit')) {
        throw RatingsException(RatingsProblem.limitReached, err);
      }
      return null; // "Movie not found!", "Incorrect IMDb ID.", …
    }
    final r = TitleRatings.fromOmdb(json);
    return r.isEmpty && r.imdbId.isEmpty ? null : r;
  }

  /// JSON body, null on 404, throws [RatingsException] otherwise.
  Future<Map<String, dynamic>?> _get(Uri uri) async {
    http.Response resp;
    try {
      resp = await _http.get(uri).timeout(timeout);
    } catch (e) {
      // Not '$e': a ClientException prints its URL, which holds the key.
      final why = e is http.ClientException ? e.message : '${e.runtimeType}';
      throw RatingsException(RatingsProblem.unavailable, why);
    }
    if (resp.statusCode == 404) return null;
    if (resp.statusCode == 401) {
      throw const RatingsException(RatingsProblem.badKey);
    }
    if (resp.statusCode == 429) {
      throw const RatingsException(RatingsProblem.limitReached);
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw RatingsException(
        RatingsProblem.unavailable,
        'HTTP ${resp.statusCode}',
      );
    }
    try {
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      throw const RatingsException(RatingsProblem.unavailable, 'bad JSON');
    }
  }
}
