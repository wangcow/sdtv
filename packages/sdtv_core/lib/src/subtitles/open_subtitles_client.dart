import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// What to look subtitles up for. Ids first (exact); [query] (title) only
/// when there is no id. For an episode the ids are the show's.
class SubtitleQuery {
  const SubtitleQuery({
    required this.language,
    this.imdbId = '',
    this.tmdbId = '',
    this.query = '',
    this.year = 0,
    this.season = 0,
    this.episode = 0,
  });

  /// ISO 639-1 ("en").
  final String language;
  final String imdbId;
  final String tmdbId;
  final String query;
  final int year;

  /// Season and episode numbers; 0 for a movie.
  final int season;
  final int episode;

  bool get isEpisode => season > 0 && episode > 0;

  bool get hasId => _imdbNumber(imdbId).isNotEmpty || tmdbId.trim().isNotEmpty;
}

/// One subtitle file found on OpenSubtitles.
class SubtitleHit {
  const SubtitleHit({
    required this.fileId,
    required this.language,
    this.release = '',
    this.downloads = 0,
    this.fps = 0,
    this.trusted = false,
    this.machineTranslated = false,
    this.hearingImpaired = false,
  });

  final int fileId;
  final String language;
  final String release;
  final int downloads;
  final double fps;
  final bool trusted;
  final bool machineTranslated;
  final bool hearingImpaired;
}

enum SubtitlesProblem { badKey, badLogin, limitReached, unavailable }

class SubtitlesException implements Exception {
  const SubtitlesException(this.problem, [this.detail = '']);

  final SubtitlesProblem problem;
  final String detail;

  @override
  String toString() =>
      'SubtitlesException($problem${detail.isEmpty ? '' : ': $detail'})';
}

/// OpenSubtitles.com (REST API v1) with the user's own API key and,
/// optionally, account (a login raises the daily download allowance).
///
/// Never logs the key, the password or the token.
class OpenSubtitlesClient {
  OpenSubtitlesClient({
    required this.apiKey,
    this.username = '',
    this.password = '',
    this.userAgent = 'sdtv v1',
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 10),
  }) : _http = httpClient ?? http.Client();

  final String apiKey;
  final String username;
  final String password;
  final String userAgent;
  final Duration timeout;
  final http.Client _http;

  static const defaultHost = 'api.opensubtitles.com';

  String _host = defaultHost;
  String? _token;

  void close() => _http.close();

  Map<String, String> get _headers => {
    'Api-Key': apiKey,
    'User-Agent': userAgent,
    'Accept': 'application/json',
    'Content-Type': 'application/json',
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.https(_host, '/api/v1/$path', query);

  /// Subtitles for [q], best first: no machine translations; a frame rate
  /// matching [fps] (the file's, when known; a mismatch drifts), then
  /// trusted uploaders, then the most downloaded.
  Future<List<SubtitleHit>> search(SubtitleQuery q, {double fps = 0}) async {
    final params = <String, String>{'languages': q.language.toLowerCase()};
    final imdb = _imdbNumber(q.imdbId);
    final tmdb = q.tmdbId.trim();
    if (q.isEpisode) {
      params['type'] = 'episode';
      params['season_number'] = '${q.season}';
      params['episode_number'] = '${q.episode}';
      if (imdb.isNotEmpty) {
        params['parent_imdb_id'] = imdb;
      } else if (tmdb.isNotEmpty) {
        params['parent_tmdb_id'] = tmdb;
      } else {
        params['query'] = q.query.toLowerCase();
      }
    } else {
      params['type'] = 'movie';
      if (imdb.isNotEmpty) {
        params['imdb_id'] = imdb;
      } else if (tmdb.isNotEmpty) {
        params['tmdb_id'] = tmdb;
      } else {
        params['query'] = q.query.toLowerCase();
        if (q.year > 0) params['year'] = '${q.year}';
      }
    }
    // The API asks for parameters in alphabetical order (else it redirects).
    final sorted = {
      for (final k in params.keys.toList()..sort()) k: params[k]!,
    };
    final body = await _json(
      () => _http.get(_uri('subtitles', sorted), headers: _headers),
    );
    final data = body['data'];
    if (data is! List) return const [];
    final hits = <SubtitleHit>[];
    for (final item in data) {
      if (item is! Map) continue;
      final a = item['attributes'];
      if (a is! Map) continue;
      final files = a['files'];
      if (files is! List || files.isEmpty || files.first is! Map) continue;
      final fileId = int.tryParse('${(files.first as Map)['file_id']}');
      if (fileId == null) continue;
      final hit = SubtitleHit(
        fileId: fileId,
        language: '${a['language'] ?? q.language}',
        release: '${a['release'] ?? ''}',
        downloads: int.tryParse('${a['download_count']}') ?? 0,
        fps: double.tryParse('${a['fps']}') ?? 0,
        trusted: a['from_trusted'] == true,
        machineTranslated:
            a['machine_translated'] == true || a['ai_translated'] == true,
        hearingImpaired: a['hearing_impaired'] == true,
      );
      if (!hit.machineTranslated) hits.add(hit);
    }
    bool fpsOk(SubtitleHit h) =>
        fps <= 0 || h.fps <= 0 || (h.fps - fps).abs() < 0.05;
    int rank(bool b) => b ? 0 : 1;
    hits.sort((a, b) {
      final f = rank(fpsOk(a)).compareTo(rank(fpsOk(b)));
      if (f != 0) return f;
      final t = rank(a.trusted).compareTo(rank(b.trusted));
      if (t != 0) return t;
      return b.downloads.compareTo(a.downloads);
    });
    return hits;
  }

  /// The subtitle file's bytes (SubRip). Uses one of the day's downloads.
  Future<Uint8List> download(int fileId) async {
    await _login();
    final body = await _json(
      () => _http.post(
        _uri('download'),
        headers: _headers,
        body: jsonEncode({'file_id': fileId, 'sub_format': 'srt'}),
      ),
    );
    final link = Uri.tryParse('${body['link'] ?? ''}');
    if (link == null || !link.hasScheme) {
      throw const SubtitlesException(SubtitlesProblem.unavailable, 'no link');
    }
    final http.Response resp;
    try {
      resp = await _http.get(link).timeout(timeout);
    } catch (e) {
      throw SubtitlesException(
        SubtitlesProblem.unavailable,
        '${e.runtimeType}',
      );
    }
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw SubtitlesException(
        SubtitlesProblem.unavailable,
        'file HTTP ${resp.statusCode}',
      );
    }
    return resp.bodyBytes;
  }

  /// Checks the account (Settings): signs in without downloading.
  Future<void> signIn() => _login();

  /// Signs in once per client when an account is set (higher daily
  /// download allowance); without one, downloads are anonymous.
  Future<void> _login() async {
    if (_token != null || username.isEmpty || password.isEmpty) return;
    final Map<String, dynamic> body;
    try {
      body = await _json(
        () => _http.post(
          _uri('login'),
          headers: _headers,
          body: jsonEncode({'username': username, 'password': password}),
        ),
        login: true,
      );
    } on SubtitlesException catch (e) {
      if (e.problem == SubtitlesProblem.badKey) {
        throw const SubtitlesException(SubtitlesProblem.badLogin);
      }
      rethrow;
    }
    final token = '${body['token'] ?? ''}';
    if (token.isEmpty) {
      throw const SubtitlesException(SubtitlesProblem.badLogin);
    }
    _token = token;
    final host = '${body['base_url'] ?? ''}'.trim();
    if (host.isNotEmpty && !host.contains('/')) _host = host;
  }

  Future<Map<String, dynamic>> _json(
    Future<http.Response> Function() send, {
    bool login = false,
  }) async {
    final http.Response resp;
    try {
      resp = await send().timeout(timeout);
    } catch (e) {
      final why = e is http.ClientException ? e.message : '${e.runtimeType}';
      throw SubtitlesException(SubtitlesProblem.unavailable, why);
    }
    final code = resp.statusCode;
    if (code == 401 || code == 403) {
      throw SubtitlesException(
        login ? SubtitlesProblem.badLogin : SubtitlesProblem.badKey,
        'HTTP $code',
      );
    }
    if (code == 406 || code == 429) {
      throw SubtitlesException(SubtitlesProblem.limitReached, 'HTTP $code');
    }
    if (code != 200) {
      throw SubtitlesException(SubtitlesProblem.unavailable, 'HTTP $code');
    }
    try {
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    throw const SubtitlesException(SubtitlesProblem.unavailable, 'bad JSON');
  }
}

/// "tt0111161" → "111161" (the API wants the number without leading zeros).
String _imdbNumber(String id) {
  final digits = id.trim().replaceFirst(
    RegExp(r'^tt', caseSensitive: false),
    '',
  );
  if (!RegExp(r'^\d+$').hasMatch(digits)) return '';
  final n = int.parse(digits);
  return n == 0 ? '' : '$n';
}
