import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv_input/sdtv_input.dart';
import 'package:sdtv_player/sdtv_player.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sdtv_core/sdtv_core.dart'
    show
        CatalogMatcher,
        LiveChannel,
        RatingsClient,
        TitleRatings,
        TmdbList,
        TmdbTitle;
import 'package:sdtv/app.dart';
import 'package:sdtv/services/screensaver_inhibitor.dart';
import 'package:sdtv/services/catalog_disk_cache.dart';
import 'package:sdtv/services/discover_cache.dart';
import 'package:sdtv/services/channel_prefs.dart';
import 'package:sdtv/ui/widgets/mpv_flutter_hud.dart';
import 'package:sdtv/ui/widgets/player_chrome.dart';
import 'package:sdtv/services/ratings_cache.dart';
import 'package:sdtv/services/settings_store.dart';
import 'package:sdtv/state/home_rows.dart';
import 'package:sdtv/state/session_controller.dart';
import 'package:sdtv/services/display_prefs.dart';
import 'package:sdtv/services/subtitle_prefs.dart';
import 'package:sdtv/ui/widgets/vod_poster_tile.dart';
import 'package:sdtv/ui/widgets/vod_title_pane.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Asset futures are cached on the process-wide bundle. A future completed
    // in a previous test's fake clock never resumes in the next test, so the
    // second demo connect sits on "loading" forever. Drop the cache and put
    // the fixture handler back (flutter_test clears mock handlers per test).
    rootBundle.clear();
    _installFixtureAssets();
  });

  testWidgets('login screen shows demo and branding', (tester) async {
    await _useWideSurface(tester);
    final settings = await SettingsStore.open();
    final session = SessionController(settings: settings);
    await tester.pumpWidget(SdtvApp(session: session));
    await _pumpFor(tester, const Duration(milliseconds: 400));

    expect(find.text('sdtv'), findsWidgets);
    expect(find.text('Continue with demo playlist'), findsOneWidget);
    expect(find.text('Product of the Wangcow Corporation'), findsOneWidget);
  });

  for (final (cat, id, name) in [
    ('1', 104, 'Mock Entertainment 2'),
    ('3', 102, 'Mock Sports HD'),
  ]) {
    testWidgets('cold start lands on the last channel played: $name', (
      tester,
    ) async {
      await _useWideSurface(tester);
      SharedPreferences.setMockInitialValues({
        'last_played.v1': jsonEncode({
          'demo': {'categoryId': cat, 'favoriteKey': 'i:$id', 'name': name},
        }),
      });
      final session = await _pumpDemo(tester);
      await _pumpFor(tester, const Duration(milliseconds: 400));

      expect(session.selectedCategoryId, cat);
      final info = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_InfoPanel',
      );
      // The info panel describes the focused channel.
      final shown = (info.evaluate().single.widget as dynamic).channel;
      expect((shown as LiveChannel).name, name);
    });
  }

  testWidgets('demo connect reaches live browse', (tester) async {
    await _useWideSurface(tester);
    final settings = await SettingsStore.open();
    final session = SessionController(settings: settings);
    await tester.pumpWidget(SdtvApp(session: session));
    await _pumpFor(tester, const Duration(milliseconds: 400));

    await tester.tap(find.text('Continue with demo playlist'));
    await _pumpFor(tester, const Duration(milliseconds: 400));

    expect(find.textContaining('CATEGORIES'), findsOneWidget);
    expect(find.text('Entertainment'), findsOneWidget);
    // Playlist type and account are in ☰, not the header.
    expect(find.textContaining('DEMO'), findsNothing);
    // Footer controls render as key caps + actions. X no longer hides in
    // the guide, and → guide is gone (the guide is already on screen).
    expect(find.text('LB/RB'), findsOneWidget);
    expect(find.text('X'), findsNothing);
    expect(find.textContaining('guide'), findsNothing);
  });

  testWidgets('A on a live channel plays on mpv without asking', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _RecordingMpv();
    await _pumpDemo(tester, mpv: mpv);
    await _pumpUntil(tester, find.textContaining('Mock Entertainment 1'));

    // A on the category column enters the guide. A again plays. The second
    // press is ignored for 280ms of wall clock (DateTime, not the test clock).
    _invoke(tester, find.text('CATEGORIES'), const SdtvConfirmIntent());
    await tester.pump();
    await _pastActivateCooldown(tester);
    _invoke(
      tester,
      find.textContaining('Mock Entertainment 1').first,
      const SdtvConfirmIntent(),
    );
    await _pumpUntilIdle(tester, () => mpv.plays.isNotEmpty);

    expect(mpv.plays, hasLength(1));
    expect(mpv.plays.single.vod, isFalse);
    expect(find.text('Play'), findsNothing);
    expect(find.text('mpv overlay'), findsNothing);
    // Let the live path's "mini guide once mpv is up" wait run out.
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('live guide: categories fold in the channels; hints name it', (
    tester,
  ) async {
    await _useWideSurface(tester);
    await _pumpDemo(tester);
    await _pumpUntil(tester, find.textContaining('Mock Entertainment 1'));
    double railWidth() => tester.getSize(find.byType(ClipRect).first).width;

    // On the categories: the list is open; A names the category.
    expect(railWidth(), greaterThan(100));
    expect(find.text('open Entertainment'), findsOneWidget);

    // → into the channels: the list folds; A names the channel.
    await _pastActivateCooldown(tester);
    _invoke(
      tester,
      find.text('CATEGORIES'),
      const DirectionalFocusIntent(TraversalDirection.right),
    );
    await tester.pump();
    expect(railWidth(), 0);
    expect(find.textContaining('watch Mock Entertainment'), findsOneWidget);
    expect(find.text('star'), findsOneWidget);

    // ← brings it back.
    await _pastActivateCooldown(tester);
    _invoke(
      tester,
      find.text('CATEGORIES'),
      const DirectionalFocusIntent(TraversalDirection.left),
    );
    await tester.pump();
    expect(railWidth(), greaterThan(100));
  });

  testWidgets('LB/RB away from Live and back keeps its category', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));

    // Pick Sports (tap = the pad's A on the category).
    await tester.tap(find.text('Sports'));
    await tester.pump();
    final sportsId = session.selectedCategoryId;
    String cursorOn() {
      bool on(Widget w) {
        if (w.runtimeType.toString() != '_CategoryRow') return false;
        final d = w as dynamic;
        return d.selected == true || d.dimSelected == true;
      }

      final row = tester.widgetList(find.byWidgetPredicate(on)).single;
      return (row as dynamic).label as String;
    }

    expect(cursorOn(), 'Sports');

    Future<void> bumper(Intent i) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, i);
      await _pumpFor(tester, const Duration(milliseconds: 300));
    }

    await bumper(const SdtvPageDownIntent()); // → Movies
    expect(session.guideSection, GuideSection.movies);
    await bumper(const SdtvPageUpIntent()); // ← Live
    expect(session.guideSection, GuideSection.live);

    // The cursor is on Sports again, the category whose channels show.
    expect(session.selectedCategoryId, sportsId);
    expect(cursorOn(), 'Sports');
  });

  testWidgets('title page shows IMDb / Rotten Tomatoes / Metacritic', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await session.setGuideSection(GuideSection.movies);
    await _pumpUntil(tester, find.text('Demo Feature'));

    await tester.runAsync(() => session.setRatingsKey(omdb: 'abcd1234'));
    await tester.tap(find.text('Demo Feature'));
    await _pumpUntil(tester, find.text('Play Now'));
    for (var i = 0; i < 20 && find.byType(RatingsRow).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    String? value(String label) =>
        tester.widget<Text>(find.byKey(ValueKey('rating-$label'))).data;
    expect(session.detailRatings?.imdb, '6.1');
    expect(value('IMDb'), '6.1');
    expect(value('Rotten Tomatoes'), '91%');
    expect(value('Metacritic'), '70');
  });

  testWidgets('Play Now on a movie plays on mpv', (tester) async {
    await _useWideSurface(tester);
    final mpv = _RecordingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    await session.setGuideSection(GuideSection.movies);
    await _pumpUntil(tester, find.text('Demo Feature'));

    await tester.tap(find.text('Demo Feature'));
    await _pumpUntil(tester, find.text('Play Now'));
    await tester.tap(find.text('Play Now'));
    await _pumpUntilIdle(tester, () => mpv.plays.isNotEmpty);

    expect(mpv.plays, hasLength(1));
    expect(mpv.plays.single.vod, isTrue);
    expect(find.text('mpv overlay'), findsNothing);
  });

  testWidgets('episode Play Now and a file trailer play on mpv', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _RecordingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    await session.setGuideSection(GuideSection.series);
    await _pumpUntil(tester, find.text('Harbor Nights'));

    await tester.tap(find.text('Harbor Nights'));
    await _pumpUntil(tester, find.text('Play Now'));
    await _pumpUntilIdle(
      tester,
      () => session.seriesCatalog != null && !session.vodDetailLoading,
    );
    await tester.tap(find.text('Play Now'));
    await _pumpUntilIdle(tester, () => mpv.plays.isNotEmpty);
    expect(mpv.plays.single.vod, isTrue);

    await _pumpUntil(tester, find.text('Watch trailer'));
    await tester.tap(find.text('Watch trailer'));
    await _pumpUntilIdle(tester, () => mpv.plays.length == 2);
    expect(mpv.plays, hasLength(2));
  });

  testWidgets('keys pressed in the mpv window drive sdtv', (tester) async {
    await _useWideSurface(tester);
    final mpv = _WatchingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    expect(session.isWatchingExternal, isTrue);

    mpv.handleMpvEvent({
      'event': 'client-message',
      'args': ['sdtv-key', 'quit'],
    });
    await tester.pump();
    await _pumpUntilIdle(tester, () => mpv.quits > 0);
    expect(mpv.quits, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('search page: rows by kind, keyboard moves through them', (
    tester,
  ) async {
    await _useWideSurface(tester);
    await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Entertainment'));

    _invoke(tester, find.text('CATEGORIES'), const SdtvSearchIntent());
    await _pumpUntil(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'o');
    await _pumpFor(tester, const Duration(milliseconds: 600));
    expect(find.textContaining('LIVE TV  ·'), findsOneWidget);
    expect(find.textContaining('MOVIES  ·'), findsOneWidget);
    expect(find.textContaining('TV SHOWS  ·'), findsOneWidget);

    String selected() {
      final cards = find.byWidgetPredicate((w) {
        final t = w.runtimeType.toString();
        return (t == '_ChannelCard' || t == '_PosterCard') &&
            (w as dynamic).selected == true;
      });
      if (cards.evaluate().isEmpty) return 'box';
      return ((cards.evaluate().first.widget as dynamic).hit as dynamic).title
          as String;
    }

    Future<void> press(LogicalKeyboardKey key) async {
      await _pastActivateCooldown(tester);
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.pump();
    }

    expect(selected(), 'box');
    await press(LogicalKeyboardKey.arrowDown);
    final firstLive = selected();
    expect(firstLive, isNot('box'));
    await press(LogicalKeyboardKey.arrowRight);
    final secondLive = selected();
    expect(secondLive, isNot(firstLive));
    await press(LogicalKeyboardKey.arrowDown);
    final movie = selected();
    expect(movie, isNot(secondLive));
    // ↑ returns to the same Live card (each row keeps its column).
    await press(LogicalKeyboardKey.arrowUp);
    expect(selected(), secondLive);
    await press(LogicalKeyboardKey.arrowUp);
    expect(selected(), 'box');
  });

  for (final (title, section) in [
    ('Demo Feature', GuideSection.movies),
    ('Harbor Nights', GuideSection.series),
  ]) {
    testWidgets('A on a search result opens the $title page', (tester) async {
      await _useWideSurface(tester);
      final session = await _pumpDemo(tester);
      await _pumpUntil(tester, find.text('Entertainment'));

      _invoke(tester, find.text('CATEGORIES'), const SdtvSearchIntent());
      await _pumpUntil(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), title);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      Future<void> press(LogicalKeyboardKey key) async {
        await _pastActivateCooldown(tester);
        await tester.sendKeyEvent(key);
        await tester.pump();
        await tester.pump();
      }

      await press(LogicalKeyboardKey.arrowDown); // into the results
      await press(LogicalKeyboardKey.enter);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      expect(session.guideSection, section);
      expect(find.text('Play Now'), findsWidgets); // the title page
      expect(find.byType(TextField), findsNothing); // search closed

      // B goes back to the grid (no title page).
      await press(LogicalKeyboardKey.escape);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(find.text('Play Now'), findsNothing);
      expect(find.widgetWithText(VodPosterTile, title), findsOneWidget);
      await _pumpFor(tester, const Duration(seconds: 5));
    });
  }

  for (final title in ['Demo Feature', 'Harbor Nights']) {
    testWidgets('searched from Home, A on $title opens its page; B is Home', (
      tester,
    ) async {
      await _useWideSurface(tester);
      await _pumpDemo(tester);
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, const SdtvPageUpIntent());
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);

      _invoke(tester, find.byType(Scaffold).last, const SdtvSearchIntent());
      await _pumpUntil(tester, find.byType(TextField));
      await tester.enterText(find.byType(TextField), title);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      Future<void> press(LogicalKeyboardKey key) async {
        await _pastActivateCooldown(tester);
        await tester.sendKeyEvent(key);
        await tester.pump();
        await tester.pump();
      }

      await press(LogicalKeyboardKey.arrowDown); // into the results
      await press(LogicalKeyboardKey.enter);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      // The title page, not Home drawn over it.
      expect(find.byKey(const ValueKey('home-pane')), findsNothing);
      expect(find.text('Play Now'), findsWidgets);

      await press(LogicalKeyboardKey.escape);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
      await _pumpFor(tester, const Duration(seconds: 5));
    });
  }

  testWidgets('↑ on the first menu row wraps to Exit sdtv', (tester) async {
    await _useWideSurface(tester);
    await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Entertainment'));

    _invoke(tester, find.text('CATEGORIES'), const SdtvMenuIntent());
    await _pumpUntil(tester, find.text('Exit sdtv'));
    String selected() => _focusedMenuRow();

    expect(selected(), 'Search');
    await _pastActivateCooldown(tester);
    _invoke(
      tester,
      find.text('Exit sdtv'),
      const DirectionalFocusIntent(TraversalDirection.up),
    );
    await tester.pump();
    expect(selected(), 'Exit sdtv');
    await _pastActivateCooldown(tester);
    _invoke(
      tester,
      find.text('Exit sdtv'),
      const DirectionalFocusIntent(TraversalDirection.down),
    );
    await tester.pump();
    expect(selected(), 'Search');
  });

  testWidgets('Last ch flips between the last two channels', (tester) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    final chans = session.channelsInCategory;
    expect(chans.length, greaterThanOrEqualTo(2));

    unawaited(session.watchChannel(chans[0]));
    await tester.pump();
    expect(session.nowPlaying?.streamId, chans[0].streamId);
    expect(session.hasLastChannel, isFalse);

    await session.watchChannelAdjacent(1);
    expect(session.nowPlaying?.streamId, chans[1].streamId);
    expect(session.hasLastChannel, isTrue);

    await _pastActivateCooldown(tester); // zap debounce is wall-clock
    await session.watchLastChannel();
    expect(session.nowPlaying?.streamId, chans[0].streamId);

    await _pastActivateCooldown(tester);
    await session.watchLastChannel();
    expect(session.nowPlaying?.streamId, chans[1].streamId);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('channel history: Last ch across categories; View / X flip', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    final a = session.allChannels.first;
    final b = session.allChannels.firstWhere(
      (c) => c.categoryId != a.categoryId,
    );
    session.selectCategory(a.categoryId);
    unawaited(session.watchChannel(a));
    await tester.pump();

    // Straight to a channel in another category (as from Recent).
    await session.watchJumpTo(b);
    expect(session.nowPlaying?.favoriteKey, b.favoriteKey);
    expect(session.lastChannel?.favoriteKey, a.favoriteKey);
    // Saved, so it's still there next launch.
    expect(_lastSettings!.recentChannels(session.prefsScope), [
      b.favoriteKey,
      a.favoriteKey,
    ]);

    // Y (the default previous-channel button) flips back, and stars
    // nothing…
    final favs = session.favoriteChannels.length;
    await _pastActivateCooldown(tester);
    _invoke(tester, find.byType(Scaffold).last, const SdtvFavoriteIntent());
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(session.nowPlaying?.favoriteKey, a.favoriteKey);
    expect(session.favoriteChannels.length, favs);
    // … and LB/RB now step through a's category.
    await _pastActivateCooldown(tester);
    await session.watchChannelAdjacent(1);
    expect(session.nowPlaying?.categoryId, a.categoryId);

    // Set to X: X flips (instead of muting), and Y still stars nothing.
    await session.stepLastChannelButton(1);
    expect(session.lastChannelButton, LastChannelButton.x);
    _invoke(tester, find.byType(Scaffold).last, const SdtvFavoriteIntent());
    await tester.pump();
    expect(session.favoriteChannels.length, favs);
    final before = session.nowPlaying!.favoriteKey;
    final last = session.lastChannel!.favoriteKey;
    await _pastActivateCooldown(tester);
    _invoke(tester, find.byType(Scaffold).last, const SdtvMuteIntent());
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(session.nowPlaying?.favoriteKey, last);
    expect(session.lastChannel?.favoriteKey, before);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('Y flips between two channels, never older ones', (tester) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    final chans = session.allChannels.take(3).toList();
    unawaited(session.watchChannel(chans[0]));
    await tester.pump();
    for (final c in chans.skip(1)) {
      await _pastActivateCooldown(tester);
      await session.watchJumpTo(c);
    }
    expect(session.recentChannels.length, 2); // older one kept for Recent

    final seen = <String>[];
    for (var i = 0; i < 4; i++) {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, const SdtvFavoriteIntent());
      await _pumpFor(tester, const Duration(milliseconds: 300));
      seen.add(session.nowPlaying!.favoriteKey);
    }
    final b = chans[1].favoriteKey, c = chans[2].favoriteKey;
    expect(seen, [b, c, b, c]);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('channels zapped past with LB/RB count after 10s', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    final chans = session.channelsInCategory;
    expect(chans.length, greaterThanOrEqualTo(2));
    unawaited(session.watchChannel(chans[0]));
    await tester.pump();
    List<String> saved() => _lastSettings!.recentChannels(session.prefsScope);

    await session.watchChannelAdjacent(1);
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(saved(), [chans[0].favoriteKey]); // only passing through so far

    await _pumpFor(tester, const Duration(seconds: 9));
    expect(saved(), [chans[1].favoriteKey, chans[0].favoriteKey]);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('overlay Recent: the button opens the strip; A switches', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    final chans = session.channelsInCategory;
    expect(session.recentChannelsStyle, RecentChannelsStyle.always);
    await session.nextRecentChannelsStyle(); // Recent button
    unawaited(session.watchChannel(chans[0]));
    await tester.pump();
    await session.watchJumpTo(chans[1]);
    await _pumpFor(tester, const Duration(milliseconds: 300));

    final hud = tester.state<MpvFlutterHudState>(find.byType(MpvFlutterHud));
    PlayerChrome chrome() =>
        tester.widget<PlayerChrome>(find.byType(PlayerChrome));
    expect(chrome().buttons, contains(PlayerChromeFocus.recent));
    expect(chrome().recent, isEmpty); // closed until asked

    // Play → Next ch → Last ch → Recent, then A.
    while (chrome().focus != PlayerChromeFocus.recent) {
      hud.horizontal(1);
      await tester.pump();
    }
    hud.confirm();
    await tester.pump();
    expect(chrome().recent.map((r) => r.name), contains(chans[0].name));
    expect(chrome().recentFocus, 0);

    await _pastActivateCooldown(tester);
    hud.confirm(); // A on the first: chans[0]
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(session.nowPlaying?.favoriteKey, chans[0].favoriteKey);
    expect(chrome().recent, isEmpty);

    // Always shown: up with the overlay; ↑ goes into it, B back out.
    await session.nextRecentChannelsStyle();
    hud.horizontal(1); // wake the overlay
    await tester.pump();
    expect(chrome().buttons, isNot(contains(PlayerChromeFocus.recent)));
    expect(chrome().recent, isNotEmpty);
    hud.vertical(-1);
    await tester.pump();
    expect(chrome().recentFocus, 0);
    expect(hud.handleBack(), isTrue);
    await tester.pump();
    expect(chrome().recentFocus, isNull);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('Next ep plays the following episode, across seasons', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    await session.setGuideSection(GuideSection.series);
    await _pumpUntil(tester, find.text('Harbor Nights'));
    final show = session.seriesInCategory.firstWhere(
      (s) => s.name == 'Harbor Nights',
    );
    await tester.runAsync(() => session.openSeriesDetail(show));
    await _pumpUntilIdle(tester, () => session.seriesCatalog != null);
    final first = session.seriesCatalog!.firstEpisode!;

    unawaited(session.watchSeriesEpisode(show, first, fromBeginning: true));
    await tester.pump();
    expect(session.nowPlayingEpisode?.title, 'Pilot');
    expect(session.nextEpisode?.title, 'Fog Line');

    await session.watchNextEpisode();
    expect(session.nowPlayingEpisode?.title, 'Fog Line');
    expect(session.nextEpisode?.season, 2); // S2E1 comes next

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 5)),
    ); // advance debounce is wall-clock
    await session.watchNextEpisode();
    expect(session.nowPlayingEpisode?.title, 'Low Tide');
    expect(mpv.loads.length, 3);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('screensaver is held while playing, not while paused or after', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final saver = _RecordingInhibitor();
    final session = await _pumpDemo(tester, mpv: mpv, screensaver: saver);
    expect(saver.states, isEmpty); // guide only

    unawaited(session.watchChannel(session.channelsInCategory.first));
    await tester.pump();
    expect(saver.states, [true]);

    void pause(bool paused) => mpv.handleMpvEvent({
      'event': 'property-change',
      'name': 'pause',
      'data': paused,
    });
    pause(true);
    await tester.pump(); // stream events arrive on a microtask
    expect(saver.states, [true, false]);
    pause(false);
    await tester.pump();
    expect(saver.states, [true, false, true]);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
    expect(saver.states.last, isFalse); // back in the guide
  });

  testWidgets('B on the error card closes it and keeps playing', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    unawaited(session.watchChannel(session.channelsInCategory.first));
    await tester.pump();

    await mpv.showPlaybackError(channelName: 'x');
    expect(session.watchStallOpen, isTrue);

    await session.watchBack();
    expect(session.watchStallOpen, isFalse);
    expect(session.isWatchingExternal, isTrue); // still playing, not quit

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('the error card closes itself once playback moves again', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final mpv = _PlayingMpv();
    final session = await _pumpDemo(tester, mpv: mpv);
    unawaited(session.watchChannel(session.channelsInCategory.first));
    await tester.pump();
    await mpv.showPlaybackError(channelName: 'x');
    expect(session.watchStallOpen, isTrue);

    // The stall watch polls every second; the clock moves 1s per poll.
    for (var t = 10.0; t <= 14 && session.watchStallOpen; t++) {
      mpv.position = t;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
    }
    expect(session.watchStallOpen, isFalse);
    expect(session.isWatchingExternal, isTrue);

    mpv.finish();
    await _pumpFor(tester, const Duration(seconds: 6));
  });

  testWidgets('LB/RB cycle Live, Movies and TV Shows', (tester) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    expect(session.guideSection, GuideSection.live);

    Future<void> bumper(Intent intent) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, intent);
      await _pumpFor(tester, const Duration(milliseconds: 300));
    }

    await bumper(const SdtvPageDownIntent());
    expect(session.guideSection, GuideSection.movies);
    await bumper(const SdtvPageDownIntent());
    expect(session.guideSection, GuideSection.series);
    await bumper(const SdtvPageDownIntent()); // wraps to Home
    expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
    await bumper(const SdtvPageDownIntent());
    expect(session.guideSection, GuideSection.live);
    expect(find.byKey(const ValueKey('home-pane')), findsNothing);
    await bumper(const SdtvPageUpIntent()); // Home
    await bumper(const SdtvPageUpIntent());
    expect(session.guideSection, GuideSection.series);
  });

  testWidgets('B: channel → its category → top of list → Home → ☰', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));

    Future<void> press(Intent i) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, i);
      await _pumpFor(tester, const Duration(milliseconds: 300));
    }

    await tester.tap(find.text('Sports'));
    await tester.pump();
    final sports = session.selectedCategoryId;
    await press(const SdtvConfirmIntent()); // into the channels

    await press(const SdtvBackIntent()); // → Sports, still selected
    expect(session.selectedCategoryId, sports);
    expect(find.byKey(const ValueKey('home-pane')), findsNothing);

    await press(const SdtvBackIntent()); // → top of the list
    expect(session.selectedCategoryId, isNot(sports));
    expect(find.byKey(const ValueKey('home-pane')), findsNothing);

    await press(const SdtvBackIntent()); // → Home
    expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
    expect(find.text('Exit sdtv'), findsNothing);

    await press(const SdtvBackIntent()); // → ☰
    expect(find.text('Exit sdtv'), findsOneWidget);
  });

  testWidgets('Home: rows, A opens a title, B comes back to Home', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));

    Future<void> press(Intent i) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, i);
      await _pumpFor(tester, const Duration(milliseconds: 300));
    }

    await press(const SdtvPageUpIntent()); // Live → Home
    await _pumpUntil(tester, find.text('Recently added movies'));
    // No TMDB key: no TMDB rows.
    expect(find.text('Trending movies this week'), findsNothing);
    expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
    expect(find.text('New episodes & shows'), findsOneWidget);

    // Newest first: the mock's last movie was added last.
    final newest = [...session.allVod]
      ..sort((a, b) => b.added.compareTo(a.added));
    await press(
      const DirectionalFocusIntent(TraversalDirection.down),
    ); // into the rows
    await press(const SdtvConfirmIntent());
    await _pumpUntil(tester, find.text('Play Now'));
    expect(session.vodDetailItem?.name, newest.first.name);
    expect(session.guideSection, GuideSection.movies);
    expect(find.byKey(const ValueKey('home-pane')), findsNothing);

    await press(const SdtvBackIntent());
    expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
    expect(find.text('Recently added movies'), findsOneWidget);

    // With a TMDB key, TMDB's trending movies the provider has, in TMDB's
    // order (the one it lacks is left out).
    await tester.runAsync(() => session.setRatingsKey(tmdb: 'k'));
    await tester.runAsync(() => session.refreshHomeLists());
    await tester.pump();
    final trending = session.homeRows.firstWhere(
      (r) => r.id == 'trending_movies',
    );
    expect(
      [for (final i in trending.items) (i as HomeMovie).movie.name],
      ['Laugh Track', 'Demo Feature', 'Another Title'],
    );
    expect(find.text('Trending movies this week'), findsOneWidget);
  });

  testWidgets('Home: back from a title on a low row shows the cursor', (
    tester,
  ) async {
    // Short screen: one row fits, so the last row starts off screen.
    tester.view.physicalSize = const Size(1280, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));
    await tester.runAsync(() async {
      // Enough rows that the last is well past the screen.
      await session.toggleFavorite(session.allChannels.first);
      await session.loadVodCatalog();
      await session.loadSeriesCatalog();
      for (final m in session.allVod) {
        await session.toggleVodFavorite(m);
      }
      await session.setRatingsKey(tmdb: 'k');
      await session.refreshHomeLists();
    });
    expect(
      (await _settledHomeRows(tester, session)).length,
      greaterThanOrEqualTo(5),
    );

    Future<void> press(Intent i) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, i);
      await _pumpFor(tester, const Duration(milliseconds: 400));
    }

    await press(const SdtvPageUpIntent()); // Home
    await _pumpUntil(tester, find.byKey(const ValueKey('home-pane')));
    final last = session.homeRows.length;
    for (var i = 0; i < last; i++) {
      await press(const DirectionalFocusIntent(TraversalDirection.down));
    }
    expect(find.text(session.homeRows.last.title), findsOneWidget);

    Rect focusedTile() => tester.getRect(
      find.byWidgetPredicate((w) => w is VodPosterTile && w.focused),
    );
    final screen = Offset.zero & const Size(1280, 560);
    expect(screen.contains(focusedTile().center), isTrue);

    await press(const SdtvConfirmIntent()); // title page
    await _pumpUntil(tester, find.text('Play Now'));
    await press(const SdtvBackIntent()); // back to Home
    await _pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('home-pane')), findsOneWidget);
    expect(screen.contains(focusedTile().center), isTrue);

    // B: the top row (scrolled to it, still in the rows) …
    await press(const SdtvBackIntent());
    await _pumpFor(tester, const Duration(milliseconds: 400));
    final top = find.text(session.homeRows.first.title);
    expect(screen.contains(tester.getRect(top).center), isTrue);
    // … then the tabs (no poster highlighted) …
    await press(const SdtvBackIntent());
    expect(
      find.byWidgetPredicate((w) => w is VodPosterTile && w.focused),
      findsNothing,
    );
    expect(find.text('Exit sdtv'), findsNothing);
    // … then ☰.
    await press(const SdtvBackIntent());
    expect(find.text('Exit sdtv'), findsOneWidget);
  });

  testWidgets('Home: X marks watched (out of Continue watching); undo', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));
    await tester.runAsync(() async {
      await _lastSettings!.saveWatchProgress(
        session.prefsScope,
        progressKey: 'v:9002', // Another Title, 10 min in
        positionSeconds: 600,
      );
      await session.loadVodCatalog();
    });

    Future<void> press(Intent i) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, i);
      await _pumpFor(tester, const Duration(milliseconds: 400));
    }

    await press(const SdtvPageUpIntent()); // Home
    await _pumpUntil(tester, find.text('Continue watching'));
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(find.text('watched'), findsOneWidget); // hint: X watched

    await press(const SdtvMuteIntent()); // X
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await _pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.text('Continue watching'), findsNothing);
    expect(find.text('Another Title marked as watched'), findsOneWidget);
    expect(session.watchedKeySet, contains('v:9002'));
    // Its spot is kept for an undo.
    expect(session.vodResumeSeconds(session.allVod[1]), 600);

    // The title page offers the way back.
    await tester.runAsync(() => session.setTitleWatched('v:9002', false));
    await _pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.text('Continue watching'), findsOneWidget);
  });

  testWidgets('title page: Mark as watched / unwatched', (tester) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await session.setGuideSection(GuideSection.movies);
    await _pumpUntil(tester, find.text('Demo Feature'));
    await tester.tap(find.text('Demo Feature'));
    await _pumpUntil(tester, find.text('Mark as watched'));
    await tester.tap(find.text('Mark as watched'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await _pumpFor(tester, const Duration(milliseconds: 400));
    expect(session.watchedKeySet, contains('v:9001'));
    expect(find.text('Mark as unwatched'), findsOneWidget);
  });

  testWidgets('Home: Because you watched — TMDB recommendations you have', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await _pumpUntil(tester, find.text('Sports'));
    await tester.runAsync(() async {
      await _lastSettings!.saveWatchProgress(
        session.prefsScope,
        progressKey: 'v:9002', // Another Title, 10 min in
        positionSeconds: 600,
      );
      await session.loadVodCatalog();
      await session.setRatingsKey(tmdb: 'k');
      await session.refreshHomeLists();
      await session.refreshBecauseRows();
    });
    final row = (await _settledHomeRows(
      tester,
      session,
    )).firstWhere((r) => r.title == 'Because you watched Another Title');
    // TMDB order; the watched title itself and the one the demo lacks out.
    expect(
      [for (final i in row.items) (i as HomeMovie).movie.name],
      ['Night Shift (2021)', 'Laugh Track', 'Demo Feature'],
    );
    // Right after the trending row (it may repeat its titles).
    final ids = [for (final r in session.homeRows) r.id];
    expect(ids.indexOf('because:v:9002'), ids.indexOf('trending_movies') + 1);
  });

  testWidgets('Manage categories: LB/RB tabs; hiding counts per section', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);

    Future<void> press(Intent intent) async {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, intent);
      await _pumpFor(tester, const Duration(milliseconds: 200));
    }

    // X in the guide hides nothing.
    await press(const SdtvMuteIntent());
    expect(session.hiddenCategoryCount, 0);

    // ☰ → Settings → Manage categories → RB to the Movies tab.
    await press(const SdtvMenuIntent());
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvConfirmIntent());
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvConfirmIntent());
    await press(const SdtvConfirmIntent());
    await _pumpUntil(tester, find.textContaining('A move'));
    await press(const SdtvPageDownIntent());
    await _pumpUntil(tester, find.text('Comedy'));
    expect(find.text('Action'), findsWidgets);

    // Comedy: ↓, X hides it, A picks it up, ↑ moves it above Action.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvMuteIntent());
    await press(const SdtvConfirmIntent());
    await press(const DirectionalFocusIntent(TraversalDirection.up));
    await press(const SdtvConfirmIntent());

    expect(session.isCategoryHiddenIn(GuideSection.movies, '11'), isTrue);
    expect(session.hiddenCountFor(GuideSection.movies), 1);
    expect(session.hiddenCountFor(GuideSection.live), 0);
    expect(session.hiddenCountFor(GuideSection.series), 0);
    expect(
      [
        for (final c in session.orderedCategoriesFor(GuideSection.movies))
          c.categoryName,
      ],
      ['Comedy', 'Action'],
    );
    expect(
      [for (final c in session.browseVodCategories) c.categoryName],
      ['★ Favorites', 'Action'],
    );
    // Live keeps the provider order.
    expect(
      [for (final c in session.orderedCategories) c.categoryName],
      ['Entertainment', 'News', 'Sports'],
    );

    // RB again: TV Shows. LB back to Movies keeps its order.
    await press(const SdtvPageDownIntent());
    await _pumpUntil(tester, find.text('Sci-Fi'));
    await press(const SdtvPageUpIntent());
    await _pumpUntil(tester, find.text('Comedy'));

    // Leaving saves the Movies order under its own key.
    await press(const SdtvBackIntent());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    final settings = await SettingsStore.open();
    expect(settings.categoryOrder('${session.prefsScope}#movies'), [
      '11',
      '10',
    ]);
    expect(settings.categoryOrder(session.prefsScope), isEmpty);
    await _pumpFor(tester, const Duration(seconds: 5));
  });

  testWidgets('LB/RB do not move the ☰ menu', (tester) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    _invoke(tester, find.byType(Scaffold).last, const SdtvMenuIntent());
    await _pumpUntil(tester, find.text('Exit sdtv'));
    expect(_focusedMenuRow(), 'Search');

    for (final bumper in [
      const SdtvPageDownIntent(),
      const SdtvPageUpIntent(),
    ]) {
      await _pastActivateCooldown(tester);
      _invoke(tester, find.byType(Scaffold).last, bumper);
      await tester.pump();
    }
    expect(_focusedMenuRow(), 'Search');
    expect(find.text('Exit sdtv'), findsOneWidget); // still open
    expect(session.guideSection, GuideSection.live); // no section switch
    await _pumpFor(tester, const Duration(seconds: 5));
  });

  testWidgets('Manage categories: move a category up, hide one, B back', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    List<String> guideCats() => [
      for (final c in session.browseCategories) c.categoryName,
    ];
    expect(guideCats(), ['★ Favorites', 'Entertainment', 'News', 'Sports']);

    Future<void> press(Intent intent) async {
      await _pastActivateCooldown(tester);
      final target = find.text('Manage categories').evaluate().isNotEmpty
          ? find.text('Manage categories').first
          : find.byType(Scaffold).last;
      _invoke(tester, target, intent);
      await tester.pump();
    }

    // ☰ → Settings → Manage categories (second row).
    _invoke(tester, find.byType(Scaffold).last, const SdtvMenuIntent());
    await _pumpUntil(tester, find.text('Exit sdtv'));
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvConfirmIntent());
    await _pumpUntil(tester, find.text('Switch playlist'));
    // Section list: ↓ Guide, A into its rows, A opens Manage categories.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvConfirmIntent());
    await press(const SdtvConfirmIntent());
    await _pumpUntil(tester, find.textContaining('A move'));
    expect(find.text('Sports'), findsWidgets);

    // Sports: ↓↓, A picks it up, ↑↑ moves it to the top, A drops it.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvConfirmIntent());
    expect(find.textContaining('A / B drop'), findsOneWidget);
    await press(const DirectionalFocusIntent(TraversalDirection.up));
    await press(const DirectionalFocusIntent(TraversalDirection.up));
    await press(const SdtvConfirmIntent());
    expect(find.textContaining('A move'), findsOneWidget);
    expect(guideCats(), ['★ Favorites', 'Sports', 'Entertainment', 'News']);

    // X hides the focused one (Sports, still focused at the top).
    await press(const SdtvMuteIntent());
    await _pumpFor(tester, const Duration(milliseconds: 100));
    expect(find.text('Hidden'), findsOneWidget);
    expect(guideCats(), ['★ Favorites', 'Entertainment', 'News']);

    // B leaves Manage categories for Settings, not the guide.
    await press(const SdtvBackIntent());
    expect(find.textContaining('A move'), findsNothing);
    expect(find.text('Manage categories'), findsOneWidget);

    // Leaving saves the order for this playlist.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    final settings = await SettingsStore.open();
    expect(settings.categoryOrder(session.prefsScope), ['3', '1', '2']);
    await _pumpFor(tester, const Duration(seconds: 5));
  });

  testWidgets('☰ holds the essentials; Settings holds the rest', (
    tester,
  ) async {
    await _useWideSurface(tester);
    final session = await _pumpDemo(tester);
    await session.setGuideSection(GuideSection.movies);
    await _pumpUntil(tester, find.text('Demo Feature'));

    _invoke(tester, find.text('Demo Feature'), const SdtvMenuIntent());
    await _pumpUntil(tester, find.text('Exit sdtv'));
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Sign out'), findsNothing);
    expect(find.text('Switch playlist'), findsNothing);
    // Movies categories can be hidden too.
    expect(find.textContaining('Hide “'), findsOneWidget);

    Future<void> press(Intent intent) async {
      await _pastActivateCooldown(tester);
      _invoke(
        tester,
        // Any widget of the page on top.
        [
          'Exit sdtv',
          'Settings',
        ].map(find.text).firstWhere((f) => f.evaluate().isNotEmpty).first,
        intent,
      );
      await tester.pump();
    }

    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Settings');
    await press(const SdtvConfirmIntent());
    await _pumpUntil(tester, find.text('Switch playlist'));
    // Sections on the left; only the selected section's rows on the right.
    for (final sec in ['Playlist', 'Guide', 'Display', 'Player', 'About']) {
      expect(find.text(sec), findsWidgets, reason: sec);
    }
    expect(find.text('Manage categories'), findsNothing);

    // Settings opens on the section list. ↓↓ → Display; rows stay put.
    expect(_focusedMenuRow(), 'Playlist');
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Display');
    expect(find.text('Interface size'), findsOneWidget);

    // A goes into the rows; ←→ change a value, A steps it too.
    await press(const SdtvConfirmIntent());
    expect(_focusedMenuRow(), 'Interface size');
    expect(session.uiSize, UiSize.standard);
    await press(const DirectionalFocusIntent(TraversalDirection.right));
    await tester.pump();
    expect(session.uiSize, UiSize.small);
    expect(find.byKey(const ValueKey('setting-value-Small')), findsOneWidget);
    await press(const SdtvConfirmIntent());
    await tester.pump();
    expect(session.uiSize, UiSize.standard);

    // ↓ at a section's last row stays there; B back to the sections.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Interface size');
    await press(const SdtvBackIntent());
    expect(_focusedMenuRow(), 'Display');

    // ↓ Player, → into its rows: Subtitles, Off by default.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Player');
    await press(const DirectionalFocusIntent(TraversalDirection.right));
    expect(_focusedMenuRow(), 'Subtitles');
    expect(session.subtitleMode, SubtitleMode.off);
    await press(const DirectionalFocusIntent(TraversalDirection.left));
    await tester.pump();
    expect(session.subtitleMode, SubtitleMode.on);
    expect(find.byKey(const ValueKey('setting-value-On')), findsOneWidget);

    // Languages step both ways.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Subtitle language');
    await press(const DirectionalFocusIntent(TraversalDirection.left));
    await tester.pump();
    expect(session.subtitleLanguage.label, 'Arabic');
    await press(const DirectionalFocusIntent(TraversalDirection.right));
    await tester.pump();
    expect(session.subtitleLanguage.label, 'English');

    // LB/RB jump sections from anywhere: → Ratings (rows).
    await press(const SdtvPageDownIntent());
    expect(_focusedMenuRow(), 'OMDb key');

    // A opens the key box; the pad doesn't move behind it; B saves.
    await press(const SdtvConfirmIntent());
    await tester.pump();
    expect(find.text('Paste or type the key'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '  abcd1234 ');
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const SdtvBackIntent());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Paste or type the key'), findsNothing);
    expect(session.omdbKey, 'abcd1234');
    expect(_focusedMenuRow(), 'OMDb key');
    expect(find.text('Set · ••••1234 · works'), findsOneWidget);

    // The Steam keyboard's Enter saves too: sdtv leaves the key to the box
    // (not "handled"), and Linux turns it into the box's submit.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'TMDB key (optional)');
    await press(const SdtvConfirmIntent());
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'tmdb5678');
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.enter), isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Paste or type the key'), findsNothing);
    expect(session.tmdbKey, 'tmdb5678');
    expect(_focusedMenuRow(), 'TMDB key (optional)');

    // Subtitles: the OpenSubtitles password is typed hidden and kept.
    await press(const SdtvPageDownIntent());
    expect(_focusedMenuRow(), 'OpenSubtitles key');
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'OpenSubtitles password');
    await press(const SdtvConfirmIntent());
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).obscureText, true);
    await tester.enterText(find.byType(TextField), 'hunter2');
    await press(const SdtvBackIntent());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(session.hasOpenSubtitlesPassword, isTrue);
    expect(find.text('Set · ••••'), findsOneWidget);
    expect(find.textContaining('hunter2'), findsNothing);

    await press(const SdtvPageDownIntent());
    expect(_focusedMenuRow(), 'About sdtv');
    // ← on a row with no value: back to the section list.
    await press(const DirectionalFocusIntent(TraversalDirection.left));
    expect(_focusedMenuRow(), 'About');

    // Sign out: the first A only arms it.
    await press(const DirectionalFocusIntent(TraversalDirection.down));
    expect(_focusedMenuRow(), 'Account');
    await press(const SdtvConfirmIntent());
    expect(_focusedMenuRow(), 'Sign out');
    await press(const SdtvConfirmIntent());
    expect(find.text('Press A again to sign out'), findsOneWidget);
    expect(session.phase, isNot(SessionPhase.login));

    // B: rows → sections → closed.
    await press(const SdtvBackIntent());
    expect(_focusedMenuRow(), 'Account');
    // B leaves Settings.
    await press(const SdtvBackIntent());
    expect(find.text('Sign out'), findsNothing);
    await _pumpFor(tester, const Duration(seconds: 5));
  });

  testWidgets('finished movie poster dims and a finished episode row checks', (
    tester,
  ) async {
    await _useWideSurface(tester);
    SharedPreferences.setMockInitialValues({
      'user_library.v1': jsonEncode({
        'demo': {
          'v': 1,
          'favorites': <String>[],
          'progress': <String, int>{},
          'watched': ['v:9002', 'se:8102'],
          'seriesResume': <String, Map<String, String>>{},
        },
      }),
    });
    final session = await _pumpDemo(tester);
    await session.setGuideSection(GuideSection.movies);
    await _pumpUntil(tester, find.text('Another Title'));

    expect(
      find.descendant(
        of: find.widgetWithText(VodPosterTile, 'Another Title'),
        matching: find.byType(WatchedArtScrim),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.widgetWithText(VodPosterTile, 'Demo Feature'),
        matching: find.byType(WatchedArtScrim),
      ),
      findsNothing,
    );
    final watchedTitle = tester.widget<Text>(find.text('Another Title'));
    expect(watchedTitle.style?.color?.a ?? 1, lessThan(0.7));
    final scrim = tester.widget<WatchedArtScrim>(
      find.descendant(
        of: find.widgetWithText(VodPosterTile, 'Another Title'),
        matching: find.byType(WatchedArtScrim),
      ),
    );
    expect(scrim.lifted, isFalse);

    await session.setGuideSection(GuideSection.series);
    await _pumpUntil(tester, find.text('Harbor Nights'));
    await tester.tap(find.text('Harbor Nights'));
    await _pumpUntil(tester, find.text('Seasons & episodes'));
    await _pumpUntilIdle(
      tester,
      () => session.seriesCatalog != null && !session.vodDetailLoading,
    );
    await tester.tap(find.text('Seasons & episodes'));
    await _pumpUntil(tester, find.text('E2  Fog Line'));

    expect(find.textContaining('Watched'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.byIcon(Icons.play_circle_outline), findsWidgets);
    final played = tester.widget<Text>(find.text('E2  Fog Line'));
    expect(played.style?.color?.a ?? 1, lessThan(0.7));
    final fresh = tester.widget<Text>(find.text('E1  Pilot'));
    expect(fresh.style?.color?.a ?? 0, greaterThan(0.85));
  });
}

Future<void> _useWideSurface(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1600, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

/// Advance the clock without [WidgetTester.pumpAndSettle]. The guide keeps a
/// 30s clock and short animations; settling until idle walks that clock.
Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final step = const Duration(milliseconds: 50);
  var left = total;
  while (left > Duration.zero) {
    final slice = left < step ? left : step;
    await tester.pump(slice);
    left -= slice;
  }
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets);
}

/// mpv that "plays" until [finish]: playFullscreen stays pending, loads are
/// recorded, and every stream reports healthy.
class _PlayingMpv extends ExternalMpvLauncher {
  final _done = Completer<ExternalMpvResult>();
  final loads = <Uri>[];
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Future<ExternalMpvResult> playFullscreen(
    Uri url, {
    List<({String title, Uri uri})>? playlist,
    int startIndex = 0,
    Uri? fallbackUrl,
    String? fallbackTitle,
    bool vod = false,
    Duration? startAt,
  }) {
    _running = true;
    loads.add(url);
    return _done.future;
  }

  @override
  Future<bool> loadFile(Uri url, {String? title}) async {
    loads.add(url);
    return true;
  }

  @override
  Future<bool> ensureHealthyOrShowError(
    Uri? fallback, {
    String? title,
    Duration timeout = ExternalMpvLauncher.startTimeout,
  }) async => true;

  @override
  Future<bool> sendCommand(List<Object?> command) async => true;

  /// Play position mpv reports (null: none yet).
  double? position;

  @override
  Future<Object?> getProperty(String name) async =>
      name == 'time-pos' ? position : null;

  void finish() {
    _running = false;
    _done.complete(
      const ExternalMpvResult(started: true, durationMs: 60000, userQuit: true),
    );
  }
}

class _RecordingInhibitor implements ScreenSaverInhibitor {
  final states = <bool>[];

  @override
  Future<void> setActive(bool active) async => states.add(active);

  @override
  Future<void> dispose() async {}
}

/// Reports a running mpv (so the page is in watch mode) without a process.
class _WatchingMpv extends ExternalMpvLauncher {
  int quits = 0;

  @override
  bool get isRunning => true;

  @override
  Future<void> quit() async => quits++;
}

/// Records plays instead of spawning mpv, and reports an immediate user quit.
class _RecordingMpv extends ExternalMpvLauncher {
  final plays = <({Uri url, bool vod})>[];

  @override
  Future<ExternalMpvResult> playFullscreen(
    Uri url, {
    List<({String title, Uri uri})>? playlist,
    int startIndex = 0,
    Uri? fallbackUrl,
    String? fallbackTitle,
    bool vod = false,
    Duration? startAt,
  }) async {
    plays.add((url: url, vod: vod));
    return const ExternalMpvResult(
      started: true,
      exitCode: 0,
      durationMs: 60000,
      userQuit: true,
    );
  }
}

/// OMDb stand-in: every title is "Holiday Touchdown", 6.1 / 91% / 70.
class _FakeRatings extends RatingsClient {
  _FakeRatings(String omdb, String tmdb) : super(omdbKey: omdb, tmdbKey: tmdb);

  final asked = <String>[];

  @override
  Future<TitleRatings?> lookup({
    required bool series,
    String imdbId = '',
    String tmdbId = '',
    String title = '',
    int year = 0,
  }) async {
    asked.add(imdbId.isNotEmpty ? imdbId : title);
    return const TitleRatings(
      imdbId: 'tt1234567',
      imdb: '6.1',
      rottenTomatoes: '91%',
      metacritic: '70',
    );
  }

  @override
  Future<String?> imdbIdFromTmdb(String tmdbId, {required bool series}) async =>
      'tt1234567';

  /// TMDB "trending movies": the demo's three movies (one by a TMDB-style
  /// title with a year) and one the demo provider doesn't have.
  /// TMDB search: finds the demo's "Another Title" (and a decoy).
  @override
  Future<List<TmdbTitle>> tmdbSearch(
    String query, {
    required bool series,
    int year = 0,
  }) async {
    asked.add('search:$query');
    if (series || query != 'Another Title') return const [];
    return const [
      TmdbTitle(tmdbId: '70', title: 'Another Title 2', series: false),
      TmdbTitle(tmdbId: '77', title: 'Another Title', series: false),
    ];
  }

  /// Recommendations for "Another Title": itself (left out), three the
  /// demo has, and one it doesn't.
  @override
  Future<List<TmdbTitle>> tmdbRecommendations(
    String tmdbId, {
    required bool series,
    int page = 1,
  }) async {
    asked.add('recs:$tmdbId:$page');
    if (tmdbId != '77' || page != 1) return const [];
    TmdbTitle t(String id, String title, [int year = 0]) =>
        TmdbTitle(tmdbId: id, title: title, year: year, series: false);
    return [
      t('77', 'Another Title'),
      t('5', 'Night Shift', 2021),
      t('6', 'Elsewhere'),
      t('2', 'Laugh Track'),
      t('3', 'Demo Feature'),
    ];
  }

  @override
  Future<List<TmdbTitle>> tmdbList(TmdbList list, {int page = 1}) async {
    if (list != TmdbList.trendingMovies || page != 1) return const [];
    TmdbTitle t(String id, String title) =>
        TmdbTitle(tmdbId: id, title: title, series: false);
    return [
      t('1', 'Not On This Panel'),
      t('2', 'Laugh Track'),
      t('3', 'Demo Feature'),
      t('4', 'Another Title'),
    ];
  }
}

/// Home's rows once the title index (built in the background) is ready.
Future<List<HomeRow>> _settledHomeRows(
  WidgetTester tester,
  SessionController session,
) async {
  session.homeRows; // starts the index for the current catalog
  await tester.pump();
  return session.homeRows;
}

/// The store behind the last [_pumpDemo] session (to seed watch history).
SettingsStore? _lastSettings;

Future<SessionController> _pumpDemo(
  WidgetTester tester, {
  ExternalMpvLauncher? mpv,
  ScreenSaverInhibitor? screensaver,
}) async {
  final settings = await SettingsStore.open();
  _lastSettings = settings;
  final session = SessionController(
    settings: settings,
    externalMpv: mpv,
    screensaver: screensaver,
    ratingsCache: RatingsCache.memory(),
    ratingsClient: (omdb, tmdb) => _FakeRatings(omdb, tmdb),
    discoverCache: DiscoverCache.memory(),
    catalogDisk: CatalogDiskCache.memory(),
    matcherBuilder: (m, s) async => CatalogMatcher(movies: m, shows: s),
  );
  await tester.pumpWidget(SdtvApp(session: session));
  // Let bootstrap land on login before connectDemo, or a late bootstrap
  // notify can send the session back to the login phase.
  await _pumpUntil(tester, find.text('Continue with demo playlist'));
  final connect = session.connectDemo();
  await _pumpUntil(tester, find.text('Entertainment'));
  await connect;
  return session;
}

/// flutter_test serves fixture files from UNIT_TEST_ASSETS, then drops the
/// handler when the test ends. Put it back so later tests can load mocks.
void _installFixtureAssets() {
  final folder = Platform.environment['UNIT_TEST_ASSETS'];
  final appName = Platform.environment['APP_NAME'];
  if (folder == null || appName == null) return;
  final prefix = 'packages/$appName/';
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (ByteData? message) {
        if (message == null) return null;
        var key = utf8.decode(message.buffer.asUint8List());
        var file = File('$folder/$key');
        if (!file.existsSync() && key.startsWith(prefix)) {
          key = key.substring(prefix.length);
          file = File('$folder/$key');
        }
        if (!file.existsSync()) return null;
        final encoded = Uint8List.fromList(file.readAsBytesSync());
        return SynchronousFuture<ByteData>(encoded.buffer.asByteData());
      });
}

/// Guide A is ignored for 280ms of real time. The widget clock does not
/// move [DateTime.now], so this wait has to leave the fake async zone.
Future<void> _pastActivateCooldown(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 320)),
  );
}

Future<void> _pumpUntilIdle(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 40; i++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(ready(), isTrue);
}

void _invoke(WidgetTester tester, Finder finder, Intent intent) {
  // CallbackAction.invoke returns null. A missing binding throws in debug.
  Actions.invoke(tester.element(finder), intent);
}

/// Title of the focused row in the ☰ menu or Settings.
String _focusedMenuRow() {
  final rows = find.byWidgetPredicate(
    (w) =>
        const {
          '_Row',
          '_SettingRow',
          '_SectionTab',
        }.contains(w.runtimeType.toString()) &&
        (w as dynamic).focused == true,
  );
  final w = rows.evaluate().first.widget as dynamic;
  if (w.runtimeType.toString() == '_SectionTab') return w.title as String;
  return (w.entry as dynamic).title as String;
}
