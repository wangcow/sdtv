import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/services/epg_disk_cache.dart';
import 'package:sdtv/state/session_controller.dart';
import 'package:sdtv_core/sdtv_core.dart';

EpgProgram _p(String title, DateTime start, Duration len) =>
    EpgProgram(title: title, start: start, end: start.add(len));

ShortEpg _epg(int id, DateTime fetchedAt, List<EpgProgram> listings) =>
    ShortEpg(streamId: id, listings: listings, fetchedAt: fetchedAt);

void main() {
  final now = DateTime(2026, 12, 8, 20, 10);
  const hour = Duration(hours: 1);

  group('trim', () {
    test('drops ended programmes and ones past the horizon', () {
      final e = _epg(1, now, [
        _p('ended', now.subtract(const Duration(hours: 2)), hour),
        _p('on now', now.subtract(const Duration(minutes: 10)), hour),
        _p('tomorrow', now.add(const Duration(hours: 30)), hour),
        _p('too far', now.add(const Duration(hours: 49)), hour),
      ]);
      final t = EpgDiskCache.trim(e, now);
      expect(t.listings.map((p) => p.title), ['on now', 'tomorrow']);
    });
  });

  group('prune', () {
    test('forgets channels not fetched for three days', () {
      final out = EpgDiskCache.prune({
        1: _epg(1, now.subtract(const Duration(days: 4)), [_p('a', now, hour)]),
        2: _epg(2, now.subtract(const Duration(days: 1)), [_p('b', now, hour)]),
      }, now);
      expect(out.keys, [2]);
    });

    test('drops a channel whose listings all ended, keeps empty answers', () {
      final out = EpgDiskCache.prune({
        1: _epg(1, now, [
          _p('old', now.subtract(const Duration(hours: 3)), hour),
        ]),
        2: _epg(2, now, const []),
      }, now);
      expect(out.keys, [2]);
    });

    test('caps the channel count, keeping the most recently fetched', () {
      final many = {
        for (var i = 1; i <= EpgDiskCache.maxChannels + 5; i++)
          i: _epg(i, now.subtract(Duration(minutes: i)), [_p('x', now, hour)]),
      };
      final out = EpgDiskCache.prune(many, now);
      expect(out.length, EpgDiskCache.maxChannels);
      expect(out.containsKey(1), isTrue);
      expect(out.containsKey(EpgDiskCache.maxChannels + 5), isFalse);
    });
  });

  test('file round-trip keeps titles, times and descriptions', () {
    final e = _epg(42, now, [
      EpgProgram(
        title: 'News',
        description: 'Évening ✓',
        start: now,
        end: now.add(hour),
        id: '9',
        channelId: 'bbc.uk',
      ),
    ]);
    final back = EpgDiskCache.decodeFile(EpgDiskCache.encodeFile({42: e}));
    final p = back[42]!.listings.single;
    expect(back[42]!.fetchedAt, now);
    expect(p.title, 'News');
    expect(p.description, 'Évening ✓');
    expect(p.start, now);
    expect(p.end, now.add(hour));
    expect(p.channelId, 'bbc.uk');
  });

  test('decodeFile ignores other versions and junk', () {
    expect(EpgDiskCache.decodeFile('{"v":99,"channels":[]}'), isEmpty);
    expect(EpgDiskCache.decodeFile('{"v":1,"channels":[{"id":"x"}]}'), isEmpty);
  });

  test('file name hides the scope', () {
    final name = EpgDiskCache.fileNameFor('xtream:http://host|user');
    expect(name, startsWith('guide_'));
    expect(name, isNot(contains('host')));
    expect(name, isNot(contains('user')));
  });

  test(
    'put + flush + load survives a restart; sweep removes stale files',
    () async {
      final dir = await Directory.systemTemp.createTemp('sdtv_epg_test');
      addTearDown(() => dir.delete(recursive: true));
      final real = DateTime.now();

      final a = EpgDiskCache(root: dir);
      await a.load('scope-a');
      a.put(_epg(7, real, [_p('Live', real, hour)]));
      await a.close();

      final b = EpgDiskCache(root: dir);
      final loaded = await b.load('scope-a');
      expect(loaded[7]!.listings.single.title, 'Live');
      expect(await b.load('scope-b'), isEmpty);

      final file = File('${dir.path}/${EpgDiskCache.fileNameFor('scope-a')}');
      await file.setLastModified(real.subtract(const Duration(days: 31)));
      await b.sweep();
      expect(await file.exists(), isFalse);
    },
  );

  test('an unawaited close does not clobber a newer load', () async {
    final dir = await Directory.systemTemp.createTemp('sdtv_epg_test');
    addTearDown(() => dir.delete(recursive: true));
    final real = DateTime.now();
    final c = EpgDiskCache(root: dir);
    await c.load('a');
    c.put(_epg(1, real, [_p('A', real, hour)]));
    final closing = c.close(); // source switch, not awaited
    await c.load('b');
    await closing;
    c.put(_epg(2, real, [_p('B', real, hour)]));
    await c.flush();
    expect((await EpgDiskCache(root: dir).load('b'))[2], isNotNull);
    expect((await EpgDiskCache(root: dir).load('a'))[1], isNotNull);
  });

  group('refresh policy', () {
    test('missing channel needs a fetch', () {
      expect(SessionController.epgNeedsRefresh(null, now), isTrue);
    });

    test('recent, long-running listings do not', () {
      final e = _epg(1, now.subtract(hour), [
        _p('a', now, const Duration(hours: 12)),
      ]);
      expect(SessionController.epgNeedsRefresh(e, now), isFalse);
    });

    test('listings running out within four hours do', () {
      final e = _epg(1, now.subtract(hour), [
        _p('a', now, const Duration(hours: 3)),
      ]);
      expect(SessionController.epgNeedsRefresh(e, now), isTrue);
    });

    test('anything six hours old does', () {
      final e = _epg(1, now.subtract(const Duration(hours: 7)), [
        _p('a', now, const Duration(hours: 24)),
      ]);
      expect(SessionController.epgNeedsRefresh(e, now), isTrue);
    });

    test('an empty answer is retried after an hour', () {
      expect(
        SessionController.epgNeedsRefresh(
          _epg(1, now.subtract(const Duration(minutes: 30)), const []),
          now,
        ),
        isFalse,
      );
      expect(
        SessionController.epgNeedsRefresh(
          _epg(1, now.subtract(const Duration(minutes: 61)), const []),
          now,
        ),
        isTrue,
      );
    });
  });
}
