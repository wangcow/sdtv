import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sdtv_core/sdtv_core.dart';
import 'package:test/test.dart';

Map<String, dynamic> _hit(
  int fileId, {
  int downloads = 0,
  double fps = 23.976,
  bool trusted = false,
  bool machine = false,
}) => {
  'attributes': {
    'language': 'en',
    'release': 'Release $fileId',
    'download_count': downloads,
    'fps': fps,
    'from_trusted': trusted,
    'machine_translated': machine,
    'files': [
      {'file_id': fileId},
    ],
  },
};

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code);

void main() {
  test('movie search: IMDb number, sorted params, best match first', () async {
    late Uri asked;
    late Map<String, String> headers;
    final c = OpenSubtitlesClient(
      apiKey: 'k',
      userAgent: 'sdtv v9',
      httpClient: MockClient((req) async {
        asked = req.url;
        headers = req.headers;
        return _json({
          'data': [
            _hit(1, downloads: 900, fps: 25),
            _hit(2, downloads: 50),
            _hit(3, downloads: 5000, machine: true),
            _hit(4, downloads: 40, trusted: true),
          ],
        });
      }),
    );
    final hits = await c.search(
      const SubtitleQuery(language: 'en', imdbId: 'tt0111161'),
      fps: 23.976,
    );
    expect(asked.path, '/api/v1/subtitles');
    expect(asked.query, 'imdb_id=111161&languages=en&type=movie');
    expect(headers['Api-Key'], 'k');
    expect(headers['User-Agent'], 'sdtv v9');
    // Machine translation dropped; matching fps first, trusted, downloads.
    expect(hits.map((h) => h.fileId), [4, 2, 1]);
  });

  test('episode: show id + season/episode; title when no id', () async {
    final asked = <String>[];
    final c = OpenSubtitlesClient(
      apiKey: 'k',
      httpClient: MockClient((req) async {
        asked.add(req.url.query);
        return _json({'data': []});
      }),
    );
    await c.search(
      const SubtitleQuery(
        language: 'en',
        tmdbId: '1399',
        season: 2,
        episode: 5,
      ),
    );
    await c.search(
      const SubtitleQuery(language: 'en', query: 'Night Shift', year: 2021),
    );
    expect(asked, [
      'episode_number=5&languages=en&parent_tmdb_id=1399&season_number=2'
          '&type=episode',
      'languages=en&query=night+shift&type=movie&year=2021',
    ]);
  });

  test('download: logs in once, then fetches the file', () async {
    final calls = <String>[];
    final c = OpenSubtitlesClient(
      apiKey: 'k',
      username: 'u',
      password: 'p',
      httpClient: MockClient((req) async {
        calls.add('${req.method} ${req.url.host}${req.url.path}');
        if (req.url.path.endsWith('/login')) {
          expect(jsonDecode(req.body), {'username': 'u', 'password': 'p'});
          return _json({'token': 'T', 'base_url': 'vip-api.opensubtitles.com'});
        }
        if (req.url.path.endsWith('/download')) {
          expect(req.headers['Authorization'], 'Bearer T');
          expect(jsonDecode(req.body)['file_id'], 7);
          return _json({'link': 'https://dl.example/7.srt'});
        }
        return http.Response('1\n00:00:01,000 --> 00:00:02,000\nHi\n', 200);
      }),
    );
    final bytes = await c.download(7);
    await c.download(7);
    expect(utf8.decode(bytes), contains('Hi'));
    expect(calls, [
      'POST api.opensubtitles.com/api/v1/login',
      'POST vip-api.opensubtitles.com/api/v1/download',
      'GET dl.example/7.srt',
      'POST vip-api.opensubtitles.com/api/v1/download',
      'GET dl.example/7.srt',
    ]);
  });

  test('problems: bad key, bad login, daily limit', () async {
    Future<SubtitlesProblem?> problem(int code, {bool login = false}) async {
      final c = OpenSubtitlesClient(
        apiKey: 'k',
        username: login ? 'u' : '',
        password: login ? 'p' : '',
        httpClient: MockClient((req) async => _json({}, code)),
      );
      try {
        login
            ? await c.download(1)
            : await c.search(
                const SubtitleQuery(language: 'en', imdbId: 'tt1'),
              );
      } on SubtitlesException catch (e) {
        return e.problem;
      }
      return null;
    }

    expect(await problem(401), SubtitlesProblem.badKey);
    expect(await problem(401, login: true), SubtitlesProblem.badLogin);
    expect(await problem(406), SubtitlesProblem.limitReached);
    expect(await problem(500), SubtitlesProblem.unavailable);
  });
}
