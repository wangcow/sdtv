import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sdtv_core/sdtv_core.dart';
import 'package:test/test.dart';

const _omdbHit = {
  'Title': 'Holiday Touchdown',
  'imdbID': 'tt1234567',
  'imdbRating': '6.1',
  'imdbVotes': '2,345',
  'Metascore': 'N/A',
  'Ratings': [
    {'Source': 'Internet Movie Database', 'Value': '6.1/10'},
    {'Source': 'Rotten Tomatoes', 'Value': '91%'},
    {'Source': 'Metacritic', 'Value': '70/100'},
  ],
  'Response': 'True',
};

void main() {
  group('VodInfo ids', () {
    test('tmdb_id and imdb_id from get_vod_info', () {
      final info = VodInfo.fromXtreamJson({
        'info': {
          'name': 'Holiday Touchdown (2026)',
          'tmdb_id': 98765,
          'imdb_id': 'https://www.imdb.com/title/tt1234567/',
          'releasedate': '2026-11-27',
        },
      });
      expect(info.tmdbId, '98765');
      expect(info.imdbId, 'tt1234567');
      expect(info.year, 2026);
      expect(info.bareTitle, 'Holiday Touchdown');
    });

    test('missing or zero ids are empty; year from the title', () {
      final info = VodInfo.fromXtreamJson({
        'info': {'name': 'Old One (1999)', 'tmdb_id': '0'},
      });
      expect(info.tmdbId, '');
      expect(info.imdbId, '');
      expect(info.year, 1999);
    });
  });

  group('RatingsClient', () {
    late List<Uri> calls;

    RatingsClient client(
      Object? Function(Uri) reply, {
      String tmdbKey = '',
      int status = 200,
    }) {
      calls = [];
      return RatingsClient(
        omdbKey: 'KEY',
        tmdbKey: tmdbKey,
        httpClient: MockClient((req) async {
          calls.add(req.url);
          return http.Response(jsonEncode(reply(req.url)), status);
        }),
      );
    }

    test('IMDb id goes straight to OMDb; scores parsed', () async {
      final c = client((_) => _omdbHit);
      final r = await c.lookup(series: false, imdbId: 'tt1234567');
      expect(calls.single.host, 'www.omdbapi.com');
      expect(calls.single.queryParameters['i'], 'tt1234567');
      expect(r!.imdb, '6.1');
      expect(r.rottenTomatoes, '91%');
      expect(r.metacritic, '70');
      expect(r.imdbVotes, '2,345');
    });

    test('TMDB id → IMDb id through TMDB, then OMDb', () async {
      final c = client(
        (u) => u.host == 'api.themoviedb.org'
            ? {'imdb_id': 'tt1234567'}
            : _omdbHit,
        tmdbKey: 'TK',
      );
      final r = await c.lookup(series: true, tmdbId: '42', title: 'X');
      expect(calls.first.path, '/3/tv/42/external_ids');
      expect(calls.first.queryParameters['api_key'], 'TK');
      expect(calls.last.queryParameters['i'], 'tt1234567');
      expect(r!.imdbId, 'tt1234567');
    });

    test('no ids: title + year, then title alone', () async {
      final c = client(
        (u) => u.queryParameters.containsKey('y')
            ? {'Response': 'False', 'Error': 'Movie not found!'}
            : _omdbHit,
      );
      final r = await c.lookup(
        series: false,
        title: 'Holiday Touchdown',
        year: 2026,
      );
      expect(calls, hasLength(2));
      expect(calls.first.queryParameters['y'], '2026');
      expect(calls.first.queryParameters['type'], 'movie');
      expect(calls.last.queryParameters.containsKey('y'), isFalse);
      expect(r!.rottenTomatoes, '91%');
    });

    test('not found is null; a bad key or the limit throws', () async {
      expect(
        await client(
          (_) => {'Response': 'False', 'Error': 'Movie not found!'},
        ).lookup(series: false, imdbId: 'tt0000001'),
        isNull,
      );
      expect(
        client(
          (_) => {'Response': 'False', 'Error': 'Invalid API key!'},
        ).lookup(series: false, imdbId: 'tt0000001'),
        throwsA(
          isA<RatingsException>().having(
            (e) => e.problem,
            'problem',
            RatingsProblem.badKey,
          ),
        ),
      );
      expect(
        client(
          (_) => {'Response': 'False', 'Error': 'Request limit reached!'},
        ).lookup(series: false, imdbId: 'tt0000001'),
        throwsA(
          isA<RatingsException>().having(
            (e) => e.problem,
            'problem',
            RatingsProblem.limitReached,
          ),
        ),
      );
    });

    test('ratings round-trip through JSON (disk cache)', () {
      final r = TitleRatings.fromOmdb(_omdbHit);
      final back = TitleRatings.fromJson(r.toJson());
      expect(back.rottenTomatoes, '91%');
      expect(back.imdb, '6.1');
      expect(back.metacritic, '70');
    });

    test('a network error never carries the key into logs', () async {
      final c = RatingsClient(
        omdbKey: 'SECRETKEY',
        httpClient: MockClient(
          (req) async =>
              throw http.ClientException('connection refused', req.url),
        ),
      );
      try {
        await c.lookup(series: false, imdbId: 'tt0000001');
        fail('should throw');
      } on RatingsException catch (e) {
        expect(e.problem, RatingsProblem.unavailable);
        expect('$e', isNot(contains('SECRETKEY')));
      }
    });
  });
}
