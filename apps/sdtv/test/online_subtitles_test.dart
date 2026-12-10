import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sdtv/services/settings_store.dart';
import 'package:sdtv/services/subtitle_file_cache.dart';
import 'package:sdtv/state/session_controller.dart';
import 'package:sdtv_core/sdtv_core.dart';
import 'package:sdtv_player/sdtv_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// mpv with a track list and properties, recording commands.
class _Mpv extends ExternalMpvLauncher {
  final commands = <List<Object?>>[];
  final props = <String, Object?>{'sid': 'no'};

  @override
  bool get isRunning => true;

  @override
  Future<bool> sendCommand(List<Object?> command) async {
    commands.add(command);
    if (command.first == 'sub-add') {
      props['sid'] = 9;
      props['current-tracks/sub/title'] = command[3];
    }
    if (command.length == 3 && command[1] == 'sid') props['sid'] = command[2];
    if (command.first == 'set' && command[1] == 'sub-delay') {
      props['sub-delay'] = command[2];
    }
    return true;
  }

  @override
  Future<Object?> getProperty(String name) async => props[name];
}

void main() {
  late Directory tmp;
  late _Mpv mpv;
  late List<String> calls;
  late SessionController session;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('sdtv_subs');
    SharedPreferences.setMockInitialValues({
      'flutter.subs.openSubtitlesKey': 'k',
    });
    final settings = await SettingsStore.open();
    mpv = _Mpv();
    calls = [];
    final api = MockClient((req) async {
      calls.add('${req.method} ${req.url.path} ${req.url.query}');
      if (req.url.path.endsWith('/subtitles')) {
        return http.Response(
          jsonEncode({
            'data': [
              for (final id in [11, 12])
                {
                  'attributes': {
                    'language': 'en',
                    'download_count': 100 - id,
                    'files': [
                      {'file_id': id},
                    ],
                  },
                },
            ],
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/download')) {
        final id = jsonDecode(req.body)['file_id'];
        return http.Response(jsonEncode({'link': 'https://dl.test/$id'}), 200);
      }
      return http.Response('1\n00:00:01,000 --> 00:00:02,000\nHello\n', 200);
    });
    session = SessionController(
      settings: settings,
      externalMpv: mpv,
      subtitleFiles: SubtitleFileCache(root: tmp),
      subtitlesClient: (key, user, pass) =>
          OpenSubtitlesClient(apiKey: key, httpClient: api),
    );
    session.watchingVod = true;
    session.nowPlayingVod = const VodItem(
      streamId: 501,
      name: 'Night Shift (2021)',
      categoryId: '1',
      tmdbId: '777',
    );
  });

  tearDown(() async {
    session.dispose();
    await tmp.delete(recursive: true);
  });

  test(
    'CC with no subtitles in the file fetches them and turns them on',
    () async {
      await session.watchCcPressed();

      expect(calls.first, contains('/subtitles'));
      expect(calls.first, contains('tmdb_id=777'));
      expect(calls.where((c) => c.contains('/download')), hasLength(1));
      final add = mpv.commands.firstWhere((c) => c.first == 'sub-add');
      expect(File(add[1]! as String).readAsStringSync(), contains('Hello'));
      expect(add.sublist(2), ['select', 'OpenSubtitles', 'en']);
      expect(await session.watchOnlineSubtitleOn(), isTrue);
      expect(session.hudToast?.text, 'Subtitles on · English');

      // Next time (watched again, or resumed): the kept file, no download.
      mpv.props['sid'] = 'no';
      calls.clear();
      await session.watchCcPressed();
      expect(calls, isEmpty);
      expect(mpv.commands.where((c) => c.first == 'sub-add'), hasLength(2));
    },
  );

  test('Other subtitles downloads a different file and swaps it in', () async {
    await session.watchCcPressed();
    calls.clear();
    await session.watchFindSubtitles(another: true);
    expect(calls.where((c) => c.contains('/download')), hasLength(1));
    expect(mpv.commands, anyElement(equals(['sub-remove'])));
    final adds = mpv.commands.where((c) => c.first == 'sub-add').toList();
    expect(adds.last[1], endsWith('.12.srt'));
  });

  test('CC uses a track in your language when the file has one', () async {
    mpv.props['track-list'] = [
      {'type': 'sub', 'id': 1, 'lang': 'spa'},
      {'type': 'sub', 'id': 2, 'lang': 'eng'},
    ];
    await session.watchCcPressed();
    expect(calls, isEmpty);
    expect(mpv.commands.first, ['set', 'sid', 2]);
  });

  test('Sync − / + move the subtitles 0.1 s a press, no drift', () async {
    await session.watchShiftSubtitles(1);
    await session.watchShiftSubtitles(1);
    expect(session.hudToast?.text, 'Subtitles 0.2 s later');
    await session.watchShiftSubtitles(-1);
    await session.watchShiftSubtitles(-1);
    await session.watchShiftSubtitles(-1);
    expect(session.hudToast?.text, 'Subtitles 0.1 s earlier');
    expect(mpv.props['sub-delay'], closeTo(-0.1, 1e-9));
  });

  test('☰ while watching: Exit sdtv saves, stops mpv, then quits', () async {
    var exited = false;
    session.onExitApp = () async {
      exited = true;
      // The movie was left before the app quits.
      expect(mpv.commands, anyElement(equals(['quit'])));
    };
    await session.watchOpenMenu();
    // The last row is Exit sdtv.
    await session.watchMenuMove(-1);
    await session.watchMenuConfirm();
    expect(exited, isTrue);
  });
}
