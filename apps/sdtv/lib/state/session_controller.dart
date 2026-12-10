import 'dart:collection' show UnmodifiableSetView;
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:sdtv_core/sdtv_core.dart';
import 'package:sdtv_player/sdtv_player.dart';

import '../services/mock_client_factory.dart';
import '../services/artwork_cache.dart';
import '../services/display_prefs.dart';
import '../services/catalog_disk_cache.dart';
import '../build_info.dart';
import '../services/channel_prefs.dart';
import '../services/subtitle_file_cache.dart';
import '../services/discover_cache.dart';
import '../services/ratings_cache.dart';
import 'home_rows.dart';
import '../services/epg_disk_cache.dart';
import '../services/open_external_url.dart';
import '../services/saved_source.dart';
import '../services/screensaver_inhibitor.dart';
import '../services/settings_store.dart';
import '../services/sleep_watcher.dart';
import '../services/subtitle_prefs.dart';
import 'hud_toast.dart';
import 'watch_menu.dart';
import '../services/vod_progress.dart';

enum SessionPhase { boot, login, loading, browse, error }

/// Public HLS used in demo / forced-mock mode.
const kDemoPlaybackUri = String.fromEnvironment(
  'SDTV_DEMO_STREAM',
  defaultValue:
      'https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8',
);

/// Virtual category id for starred channels (not from provider).
const kFavoritesCategoryId = '__sdtv_favorites__';

enum GuideSection { live, movies, series }

/// App-wide session: Xtream client, catalogs, and external mpv playback.
class SessionController extends ChangeNotifier {
  SessionController({
    required SettingsStore settings,
    ArtworkCache? artwork,
    EpgDiskCache? epgDisk,
    ExternalMpvLauncher? externalMpv,
    ScreenSaverInhibitor? screensaver,
    SleepWatcher? sleep,
    RatingsCache? ratingsCache,
    RatingsClient Function(String omdbKey, String tmdbKey)? ratingsClient,
    DiscoverCache? discoverCache,
    CatalogDiskCache? catalogDisk,
    Future<CatalogMatcher> Function(List<VodItem>, List<SeriesItem>)?
    matcherBuilder,
    OpenSubtitlesClient Function(String key, String user, String password)?
    subtitlesClient,
    SubtitleFileCache? subtitleFiles,
  }) : _settings = settings,
       _subsClientFactory =
           subtitlesClient ??
           ((key, user, password) => OpenSubtitlesClient(
             apiKey: key,
             username: user,
             password: password,
             userAgent: 'sdtv v${SdtvBuildInfo.version}',
           )),
       _subtitleFiles = subtitleFiles ?? SubtitleFileCache(),
       _catalogDisk = catalogDisk ?? CatalogDiskCache(),
       _buildMatcher =
           matcherBuilder ??
           ((m, s) => CatalogMatcher.build(movies: m, shows: s)),
       _ratingsCache = ratingsCache ?? RatingsCache(),
       _discoverCache = discoverCache ?? DiscoverCache(),
       _ratingsClientFactory =
           ratingsClient ??
           ((omdb, tmdb) => RatingsClient(omdbKey: omdb, tmdbKey: tmdb)),
       artwork = artwork ?? ArtworkCache(),
       _epgDisk = epgDisk ?? EpgDiskCache(),
       externalMpv = externalMpv ?? ExternalMpvLauncher(),
       _screensaver = screensaver ?? ScreenSaverInhibitor.platform(),
       _sleep = sleep ?? SleepWatcher.platform() {
    _sleep.onSleep = onSystemSleep;
    _applySubtitlePrefs();
    this.externalMpv.onPlaybackError = _showPlaybackErrorMenu;
    this.externalMpv.onToast = _showHudToast;
    _pauseSub = this.externalMpv.propertyChanges.listen((c) {
      if (c.name == 'pause') _syncScreensaver();
    });
  }

  final ScreenSaverInhibitor _screensaver;
  final SleepWatcher _sleep;

  /// Paused because the machine went to sleep mid-playback.
  bool _pausedForSleep = false;

  /// Sleep (TV off → HDMI-CEC standby on a docked Deck): pause before the
  /// machine stops, and stay paused after waking. Nothing plays until the
  /// viewer presses Play; on live that reconnects fresh at the live edge, so
  /// no stale buffer plays (through the Deck's speakers while the TV
  /// reconnects) and no dead connection shows as a failed stream.
  @visibleForTesting
  Future<void> onSystemSleep(bool goingToSleep) async {
    if (!isWatchingExternal) return;
    if (goingToSleep) {
      _pausedForSleep = true;
      _stallSince = null;
      await externalMpv.setPaused(true);
      return;
    }
    if (!_pausedForSleep) return;
    _pausedForSleep = false;
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    await externalMpv.setPaused(true);
    notifyListeners();
  }

  /// Last real display size, in physical pixels.
  Size? _display;

  /// The Deck's own screen (landscape, as Game Mode runs it).
  static const deckScreen = Size(1280, 800);

  /// The display changed size. A docked Deck whose TV went off without
  /// putting it to sleep (no HDMI-CEC standby) moves the picture to its
  /// own screen: pause, as for sleep, so the game doesn't keep playing on
  /// the Deck. Docking (the picture grows) and desktop windows don't.
  Future<void> onDisplayChanged(int width, int height) async {
    final now = Size(width.toDouble(), height.toDouble());
    final before = _display;
    _display = now;
    if (before == null || !isWatchingExternal) return;
    final onDeck =
        now == deckScreen || now == Size(deckScreen.height, deckScreen.width);
    if (!onDeck || before.width * before.height <= now.width * now.height) {
      return;
    }
    debugPrint(
      'sdtv: display ${before.width.round()}x${before.height.round()}'
      ' → Deck screen; pausing',
    );
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    await externalMpv.setPaused(true);
    notifyListeners();
  }

  StreamSubscription<({String name, Object? value})>? _pauseSub;
  bool _screensaverHeld = false;

  /// Hold off the screensaver (Steam's library slideshow in Game Mode)
  /// exactly while video plays: not paused, not back in the guide.
  void _syncScreensaver() {
    final paused = externalMpv.observedProperty('pause') == true;
    final want = isWatchingExternal && !paused;
    if (want == _screensaverHeld) return;
    _screensaverHeld = want;
    unawaited(_screensaver.setActive(want));
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _syncScreensaver();
  }

  final SettingsStore _settings;
  final ArtworkCache artwork;
  final EpgDiskCache _epgDisk;

  /// Movie / show lists from the last run, so Home fills in at launch.
  final CatalogDiskCache _catalogDisk;

  SessionPhase phase = SessionPhase.boot;
  String? errorMessage;
  UserInfo? userInfo;
  XtreamClient? _client;
  bool useDemo = true;

  /// True when catalog/playback is fixture-based (demo or SDTV_FORCE_MOCK).
  bool mockCatalog = true;

  /// M3U playlist session (direct stream URLs per channel).
  bool useM3u = false;
  String? m3uPlaylistUrl;

  List<MediaCategory> categories = const [];
  List<LiveChannel> allChannels = const [];
  String? selectedCategoryId;
  LiveChannel? nowPlaying;

  GuideSection guideSection = GuideSection.live;
  List<MediaCategory> vodCategories = const [];
  List<VodItem> allVod = const [];
  String? selectedVodCategoryId;
  VodItem? nowPlayingVod;
  bool watchingVod = false;
  bool vodCatalogReady = false;
  String? vodError;

  VodItem? vodDetailItem;
  VodInfo? vodDetail;
  bool vodDetailLoading = false;
  final Map<int, VodInfo> _vodInfoCache = {};

  List<MediaCategory> seriesCategories = const [];
  List<SeriesItem> allSeries = const [];
  String? selectedSeriesCategoryId;
  bool seriesCatalogReady = false;
  String? seriesError;
  SeriesItem? seriesDetailItem;
  SeriesCatalog? seriesCatalog;
  SeriesEpisode? nowPlayingEpisode;
  SeriesItem? nowPlayingSeries;

  final Map<int, SeriesCatalog> _seriesInfoCache = {};

  /// Ordered favorite keys for the current [favoritesScope].
  List<String> _favoriteKeys = const [];

  /// Hidden provider category ids for the current scope.
  Set<String> _hiddenCategoryIds = {};

  /// Watched movie / episode / completed-series keys for [prefsScope].
  final Set<String> _watchedKeys = {};

  // —— Player settings ——

  SubtitleMode get subtitleMode => _settings.subtitleMode;
  SubtitleLanguage get subtitleLanguage => _settings.subtitleLanguage;

  SubtitleLanguage? get audioLanguage => _settings.audioLanguage;
  LivePicture get livePicture => _settings.livePicture;

  // —— Home tab ——

  List<HomeRow> _homeRows = const [];
  Object? _homeInputs;

  /// The Home tab's rows (see [buildHomeRows]), rebuilt only when the
  /// catalog, favorites or watch history change.
  List<HomeRow> get homeRows {
    final lib = _settings.library(prefsScope);
    final inputs = (
      allVod,
      allSeries,
      allChannels,
      lib,
      _watchedKeys.length,
      _tmdbLists,
      _becauseLists,
      _catalogMatcher,
    );
    if (inputs == _homeInputs) return _homeRows;
    _homeInputs = inputs;
    final matcher = _catalogMatcher;
    return _homeRows = buildHomeRows(
      movies: allVod,
      shows: allSeries,
      favoriteChannels: favoriteChannels,
      library: lib,
      watchedKeys: _watchedKeys,
      discover: matcher == null || (_tmdbLists.isEmpty && _becauseLists.isEmpty)
          ? const []
          : buildDiscoverRows(
              _tmdbLists,
              matcher,
              because: _becauseLists,
              watchedKeys: _watchedKeys,
            ),
    );
  }

  // —— TMDB trending / popular (needs the user's TMDB key) ——

  final DiscoverCache _discoverCache;

  /// Replaced (never changed in place) so [homeRows] sees new lists.
  Map<TmdbList, List<TmdbTitle>> _tmdbLists = const {};
  List<BecauseList> _becauseLists = const [];

  /// "Because you watched" rows: for this many titles watched lately.
  static const becauseSeeds = 2;
  Future<void>? _tmdbListsLoad;

  /// Pages of 20 asked per list: more titles to find on the provider.
  static const tmdbListPages = 3;

  final Future<CatalogMatcher> Function(List<VodItem>, List<SeriesItem>)
  _buildMatcher;
  CatalogMatcher? _matcher;
  Object? _matcherInputs;

  /// Title index of the provider's catalog for the TMDB rows, rebuilt off
  /// the UI isolate when the catalog changes (slow on a big one); null
  /// until the first is ready, and the TMDB rows wait for it.
  CatalogMatcher? get _catalogMatcher {
    final inputs = (allVod, allSeries);
    if (inputs != _matcherInputs) {
      _matcherInputs = inputs;
      _buildMatcher(allVod, allSeries).then((m) {
        if (_matcherInputs != inputs) return; // catalog changed meanwhile
        _matcher = m;
        notifyListeners();
      }, onError: (Object e) => debugPrint('sdtv: title index: $e'));
    }
    return _matcher;
  }

  /// Load TMDB's lists for Home: from the cache while fresh (12h), else
  /// from TMDB. Without a TMDB key there are none. [force] skips the cache.
  Future<void> refreshHomeLists({bool force = false}) => _tmdbListsLoad ??=
      _loadTmdbLists(force).whenComplete(() => _tmdbListsLoad = null);

  Future<void> _loadTmdbLists(bool force) async {
    if (tmdbKey.isEmpty) {
      if (_tmdbLists.isNotEmpty || _becauseLists.isNotEmpty) {
        _tmdbLists = const {};
        _becauseLists = const [];
        notifyListeners();
      }
      return;
    }
    final out = <TmdbList, List<TmdbTitle>>{};
    final stale = <TmdbList>[];
    for (final list in TmdbList.values) {
      final cached = force ? null : await _discoverCache.get(list);
      if (cached != null) out[list] = cached.titles;
      if (cached == null || !cached.fresh) stale.add(list);
    }
    if (stale.isNotEmpty) {
      final client = _ratingsClientFactory(omdbKey, tmdbKey);
      try {
        for (final list in stale) {
          final titles = <TmdbTitle>[];
          for (var page = 1; page <= tmdbListPages; page++) {
            titles.addAll(await client.tmdbList(list, page: page));
          }
          out[list] = titles;
          await _discoverCache.put(list, titles);
        }
      } on RatingsException catch (e) {
        // Keep what the cache had; Home shows the other rows.
        debugPrint('sdtv: TMDB lists: ${e.problem.name}');
      } finally {
        client.close();
      }
    }
    _tmdbLists = Map.unmodifiable(out);
    notifyListeners();
    await refreshBecauseRows();
  }

  Future<void>? _becauseLoad;

  /// Rebuild "Because you watched" (cheap when cached): after a catalog
  /// loads, and when Home shows again after watching.
  Future<void> refreshBecauseRows() => _becauseLoad ??= _loadBecauseLists()
      .whenComplete(() => _becauseLoad = null);

  /// Movies and shows watched lately, newest first: (favorite key, title
  /// as the provider names it, year, series, the item).
  List<({String key, String name, int year, bool series, String tmdbId})>
  _recentlyWatched() {
    final lib = _settings.library(prefsScope);
    final movieByKey = {for (final m in allVod) m.favoriteKey: m};
    final showById = {for (final s in allSeries) '${s.seriesId}': s};
    final at = <String, int>{};
    void seen(String key, int ms) {
      if (ms > (at[key] ?? -1)) at[key] = ms;
    }

    for (final e in lib.progressUpdatedAt.entries) {
      if (UserLibrary.isVodFavoriteKey(e.key)) seen(e.key, e.value);
    }
    for (final e in lib.watchedAt.entries) {
      if (UserLibrary.isVodFavoriteKey(e.key) ||
          UserLibrary.isSeriesFavoriteKey(e.key)) {
        seen(e.key, e.value);
      }
    }
    for (final e in lib.seriesResumeUpdatedAt.entries) {
      seen('s:${e.key}', e.value);
    }
    final keys = at.keys.toList()..sort((a, b) => at[b]!.compareTo(at[a]!));
    final out =
        <({String key, String name, int year, bool series, String tmdbId})>[];
    for (final k in keys) {
      final m = movieByKey[k];
      if (m != null) {
        out.add((
          key: k,
          name: m.name,
          year: CatalogMatcher.yearIn(m.name),
          series: false,
          tmdbId: m.tmdbId,
        ));
        continue;
      }
      final show = UserLibrary.isSeriesFavoriteKey(k)
          ? showById[k.substring(2)]
          : null;
      if (show != null) {
        var y = CatalogMatcher.yearIn(show.name);
        if (y == 0 && show.releaseDate.length >= 4) {
          y = int.tryParse(show.releaseDate.substring(0, 4)) ?? 0;
        }
        out.add((
          key: k,
          name: show.name,
          year: y,
          series: true,
          tmdbId: show.tmdbId,
        ));
      }
    }
    return out;
  }

  /// "Because you watched" for the last [becauseSeeds] titles TMDB knows:
  /// the title found on TMDB (by the provider's TMDB id, else a search),
  /// then its recommendations; all cached.
  Future<void> _loadBecauseLists() async {
    if (tmdbKey.isEmpty || (allVod.isEmpty && allSeries.isEmpty)) return;
    final recent = _recentlyWatched();
    if (recent.isEmpty) {
      if (_becauseLists.isNotEmpty) {
        _becauseLists = const [];
        notifyListeners();
      }
      return;
    }
    final client = _ratingsClientFactory(omdbKey, tmdbKey);
    final out = <BecauseList>[];
    try {
      for (final w in recent.take(becauseSeeds * 2)) {
        if (out.length == becauseSeeds) break;
        final type = w.series ? 'tv' : 'movie';
        TmdbTitle? seed;
        final seedKey = w.tmdbId.isNotEmpty
            ? 'seed:$type:id:${w.tmdbId}'
            : 'seed:$type:${CatalogMatcher.normalizeTitle(w.name)}|${w.year}';
        final cachedSeed = await _discoverCache.seed(seedKey);
        if (cachedSeed != null) {
          seed = cachedSeed.title;
        } else {
          if (w.tmdbId.isNotEmpty) {
            // The provider's id: search by name only for a display title.
            final hits = await client.tmdbSearch(
              CatalogMatcher.searchText(w.name),
              series: w.series,
              year: w.year,
            );
            seed =
                hits.where((h) => h.tmdbId == w.tmdbId).firstOrNull ??
                TmdbTitle(
                  tmdbId: w.tmdbId,
                  title: CatalogMatcher.searchText(w.name),
                  year: w.year,
                  series: w.series,
                );
          } else {
            final hits = await client.tmdbSearch(
              CatalogMatcher.searchText(w.name),
              series: w.series,
              year: w.year,
            );
            seed = CatalogMatcher.bestSearchHit(hits, w.name, year: w.year);
          }
          await _discoverCache.putSeed(seedKey, seed);
        }
        if (seed == null) continue;
        final recsKey = 'recs:$type:${seed.tmdbId}';
        final cachedRecs = await _discoverCache.titles(
          recsKey,
          keepFor: DiscoverCache.keepRecommendations,
        );
        var recs = cachedRecs?.titles;
        if (cachedRecs == null || !cachedRecs.fresh) {
          recs = [
            for (var page = 1; page <= 2; page++)
              ...await client.tmdbRecommendations(
                seed.tmdbId,
                series: w.series,
                page: page,
              ),
          ];
          await _discoverCache.putTitles(recsKey, recs);
        }
        out.add(
          BecauseList(seed: seed, seedKey: w.key, recommendations: recs ?? []),
        );
      }
    } on RatingsException catch (e) {
      debugPrint('sdtv: TMDB recommendations: ${e.problem.name}');
    } finally {
      client.close();
    }
    _becauseLists = List.unmodifiable(out);
    notifyListeners();
  }

  /// Cold start on Home when it was open last time.
  bool get homeWasOpen => _settings.homeOpen;

  Future<void> setHomeOpen(bool open) => _settings.setHomeOpen(open);

  // —— Ratings (OMDb, optional TMDB) ——

  final RatingsCache _ratingsCache;
  final RatingsClient Function(String omdbKey, String tmdbKey)
  _ratingsClientFactory;
  RatingsClient? _ratingsClient;

  /// Scores for the open title page; null until looked up (or none).
  TitleRatings? detailRatings;

  /// Why the open title has no scores, when it's worth saying (bad key,
  /// daily limit); null otherwise.
  String? detailRatingsNote;

  /// Result of checking each key just saved in Settings → Ratings
  /// ("works", "refused", …); null until checked this run.
  String? omdbKeyStatus;
  String? tmdbKeyStatus;

  String get omdbKey => _settings.omdbKey;
  String get tmdbKey => _settings.tmdbKey;

  RatingsClient? get _ratings {
    if (omdbKey.isEmpty) return null;
    return _ratingsClient ??= _ratingsClientFactory(omdbKey, tmdbKey);
  }

  // —— Online subtitles (OpenSubtitles.com, the user's own key) ——

  final OpenSubtitlesClient Function(String key, String user, String password)
  _subsClientFactory;
  final SubtitleFileCache _subtitleFiles;
  OpenSubtitlesClient? _subsClient;
  bool _subsBusy = false;

  /// Result of checking the key / account just saved in Settings.
  String? subtitlesKeyStatus;
  String? subtitlesLoginStatus;

  /// Title on the subtitle tracks sdtv adds (how the HUD tells them apart).
  static const onlineSubtitleTitle = 'OpenSubtitles';

  /// How far Sync − / Sync + move the subtitles, in seconds.
  static const subtitleSyncStep = 0.1;

  String get openSubtitlesKey => _settings.openSubtitlesKey;
  String get openSubtitlesUser => _settings.openSubtitlesUser;
  bool get hasOpenSubtitlesPassword =>
      _settings.openSubtitlesPassword.isNotEmpty;

  OpenSubtitlesClient? get _subs {
    if (openSubtitlesKey.isEmpty) return null;
    return _subsClient ??= _subsClientFactory(
      openSubtitlesKey,
      _settings.openSubtitlesUser,
      _settings.openSubtitlesPassword,
    );
  }

  /// Settings → Subtitles: save the key or account, then check it.
  Future<void> setOpenSubtitles({
    String? key,
    String? user,
    String? password,
  }) async {
    if (key != null) await _settings.setOpenSubtitlesKey(key);
    if (user != null) await _settings.setOpenSubtitlesUser(user);
    if (password != null) await _settings.setOpenSubtitlesPassword(password);
    _subsClient?.close();
    _subsClient = null;
    if (key != null) subtitlesKeyStatus = null;
    if (user != null || password != null) subtitlesLoginStatus = null;
    notifyListeners();
    final client = _subs;
    if (client == null) return;
    if (key != null) {
      try {
        // The Shawshank Redemption: always has English subtitles.
        final hits = await client.search(
          const SubtitleQuery(language: 'en', imdbId: 'tt0111161'),
        );
        subtitlesKeyStatus = hits.isEmpty ? 'no answer' : 'works';
      } on SubtitlesException catch (e) {
        subtitlesKeyStatus = _subsStatusText(e.problem);
      }
    }
    if ((user != null || password != null) &&
        openSubtitlesUser.isNotEmpty &&
        hasOpenSubtitlesPassword) {
      try {
        await client.signIn();
        subtitlesLoginStatus = 'signed in';
      } on SubtitlesException catch (e) {
        subtitlesLoginStatus = _subsStatusText(e.problem);
      }
    }
    notifyListeners();
  }

  static String _subsStatusText(SubtitlesProblem p) => switch (p) {
    SubtitlesProblem.badKey => 'refused · check the key',
    SubtitlesProblem.badLogin => 'sign-in refused · check name / password',
    SubtitlesProblem.limitReached => 'limit reached · try later',
    SubtitlesProblem.unavailable => "couldn't check · offline?",
  };

  static String _subsProblemText(SubtitlesProblem p) => switch (p) {
    SubtitlesProblem.badKey =>
      'OpenSubtitles refused the key · check Settings → Subtitles',
    SubtitlesProblem.badLogin =>
      'OpenSubtitles sign-in failed · check Settings → Subtitles',
    SubtitlesProblem.limitReached =>
      "OpenSubtitles download limit reached · try later",
    SubtitlesProblem.unavailable => "Couldn't reach OpenSubtitles",
  };

  /// OpenSubtitles language code(s) for the Settings language.
  String get _osLanguage => switch (subtitleLanguage.id) {
    'pt' => 'pt-br,pt-pt',
    final id => id,
  };

  /// The playing movie or episode: a key for the file cache and what to
  /// search for. Ids from the title page, the provider, or the ratings
  /// lookup; the name when there are none.
  Future<({String key, SubtitleQuery query})?> _subtitleTarget() async {
    final ep = nowPlayingEpisode;
    final show = nowPlayingSeries;
    if (ep != null && show != null) {
      final info = _seriesInfoCache[show.seriesId]?.info;
      var imdb = info?.imdbId ?? '';
      if (imdb.isEmpty && info != null) {
        imdb = await _cachedImdb(info, series: true);
      }
      final tmdb = (info != null && info.tmdbId.isNotEmpty)
          ? info.tmdbId
          : show.tmdbId;
      return (
        key: 'ep:${show.seriesId}:${ep.season}:${ep.episodeNum}',
        query: SubtitleQuery(
          language: _osLanguage,
          imdbId: imdb,
          tmdbId: tmdb,
          query: show.name,
          season: ep.season,
          episode: ep.episodeNum,
        ),
      );
    }
    final vod = nowPlayingVod;
    if (vod == null) return null;
    final info = vodDetailItem?.streamId == vod.streamId && vodDetail != null
        ? vodDetail!
        : VodInfo.fromVodItem(vod);
    var imdb = info.imdbId;
    if (imdb.isEmpty) imdb = await _cachedImdb(info, series: false);
    return (
      key: 'v:${vod.streamId}',
      query: SubtitleQuery(
        language: _osLanguage,
        imdbId: imdb,
        tmdbId: info.tmdbId.isNotEmpty ? info.tmdbId : vod.tmdbId,
        query: info.bareTitle,
        year: info.year,
      ),
    );
  }

  /// The IMDb id the ratings lookup found for [info], if it ran.
  Future<String> _cachedImdb(VodInfo info, {required bool series}) async {
    try {
      final hit = await _ratingsCache.get(
        RatingsCache.keyFor(info, series: series),
      );
      return hit?.ratings?.imdbId ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Subtitle tracks mpv has for the playing file.
  Future<List<({Object id, String lang, String title})>> _subTracks() async {
    final raw = await externalMpv.getProperty('track-list');
    if (raw is! List) return const [];
    return [
      for (final t in raw)
        if (t is Map && '${t['type']}' == 'sub' && t['id'] != null)
          (
            id: t['id'] as Object,
            lang: '${t['lang'] ?? ''}'.toLowerCase(),
            title: '${t['title'] ?? ''}',
          ),
    ];
  }

  /// CC while watching: subtitles in your language in one press. Off → a
  /// track in the Settings language (or an unlabelled one); with none and
  /// an OpenSubtitles key, fetch one. On → the next track, as before.
  Future<void> watchCcPressed() async {
    if (!isWatchingExternal) return;
    final sid = await externalMpv.getProperty('sid');
    final off = sid == null || sid == false || sid == 'no';
    if (!watchingVod || !off) {
      await externalMpv.cycleSubtitleTrack();
      notifyListeners();
      return;
    }
    final tracks = await _subTracks();
    final codes = subtitleLanguage.codes;
    final mine =
        tracks.where((t) => codes.contains(t.lang)).firstOrNull ??
        tracks.where((t) => t.lang.isEmpty).firstOrNull;
    if (mine != null) {
      await externalMpv.sendCommand(['set', 'sid', mine.id]);
      await externalMpv.sendCommand(['set', 'sub-visibility', 'yes']);
      notifyListeners();
      return;
    }
    if (openSubtitlesKey.isNotEmpty) {
      await watchFindSubtitles();
      return;
    }
    if (tracks.isEmpty) {
      _showHudToast(
        'No subtitles in this file · add an OpenSubtitles key in '
        'Settings → Subtitles',
        durationMs: 4500,
      );
      return;
    }
    await externalMpv.cycleSubtitleTrack();
    notifyListeners();
  }

  /// Fetch subtitles for the playing movie or episode and turn them on.
  /// A file kept from before is used first (no download spent);
  /// [another]: a different file than the ones tried.
  Future<void> watchFindSubtitles({bool another = false}) async {
    if (!isWatchingExternal || !watchingVod || _subsBusy) return;
    final client = _subs;
    if (client == null) return;
    _subsBusy = true;
    final label = subtitleLanguage.label;
    try {
      final target = await _subtitleTarget();
      if (target == null) return;
      final lang = subtitleLanguage.id;
      if (!another) {
        final kept = await _subtitleFiles.latest(target.key, lang);
        if (kept != null) {
          await _addOnlineSubtitle(kept.path);
          _showHudToast('Subtitles on · $label');
          return;
        }
      }
      _showHudToast('Finding $label subtitles…', durationMs: 6000);
      final fpsRaw = await externalMpv.getProperty('container-fps');
      final fps = fpsRaw is num ? fpsRaw.toDouble() : 0.0;
      final hits = await client.search(target.query, fps: fps);
      final tried = await _subtitleFiles.fileIds(target.key, lang);
      final pick = hits.where((h) => !tried.contains(h.fileId)).firstOrNull;
      if (pick == null) {
        _showHudToast(
          hits.isEmpty
              ? 'No $label subtitles found online'
              : 'No other $label subtitles online',
          durationMs: 3500,
        );
        return;
      }
      final bytes = await client.download(pick.fileId);
      final file = await _subtitleFiles.save(
        target.key,
        lang,
        pick.fileId,
        bytes,
      );
      if (!isWatchingExternal) return;
      await _addOnlineSubtitle(file.path, replace: another);
      _showHudToast('Subtitles on · $label');
    } on SubtitlesException catch (e) {
      debugPrint('sdtv: subtitles ${e.problem}');
      _showHudToast(_subsProblemText(e.problem), durationMs: 4500);
    } catch (e) {
      debugPrint('sdtv: subtitles failed: ${e.runtimeType}');
      _showHudToast("Couldn't load subtitles", durationMs: 3500);
    } finally {
      _subsBusy = false;
    }
  }

  Future<void> _addOnlineSubtitle(String path, {bool replace = false}) async {
    if (replace && await watchOnlineSubtitleOn()) {
      await externalMpv.sendCommand(['sub-remove']);
    }
    await externalMpv.sendCommand([
      'sub-add',
      path,
      'select',
      onlineSubtitleTitle,
      subtitleLanguage.codes.first,
    ]);
    await externalMpv.sendCommand(['set', 'sub-visibility', 'yes']);
    await externalMpv.sendCommand(['set', 'sub-delay', 0]);
    notifyListeners();
  }

  /// The subtitles showing are ones sdtv fetched (Sync − / + apply).
  Future<bool> watchOnlineSubtitleOn() async {
    final sid = await externalMpv.getProperty('sid');
    if (sid == null || sid == false || sid == 'no') return false;
    final title = await externalMpv.getProperty('current-tracks/sub/title');
    return title == onlineSubtitleTitle;
  }

  /// The subtitles' timing offset in seconds (+ later, − earlier).
  Future<double> watchSubtitleDelay() async {
    final raw = await externalMpv.getProperty('sub-delay');
    return raw is num ? raw.toDouble() : 0.0;
  }

  /// Sync − / Sync +: show the subtitles earlier (−) or later (+). Returns
  /// the new offset.
  Future<double> watchShiftSubtitles(int direction) async {
    if (!isWatchingExternal) return 0;
    // Set, rounded to the step: adding 0.1 again and again drifts
    // (0.30000000000000004).
    final now = await watchSubtitleDelay();
    final next =
        ((now + direction * subtitleSyncStep) / subtitleSyncStep).round() *
        subtitleSyncStep;
    await externalMpv.sendCommand(['set', 'sub-delay', next]);
    final d = await watchSubtitleDelay();
    final secs = d.abs().toStringAsFixed(1);
    _showHudToast(
      d.abs() < 0.05
          ? 'Subtitles in sync with the file'
          : 'Subtitles $secs s ${d > 0 ? 'later' : 'earlier'}',
      durationMs: 1500,
    );
    return d;
  }

  /// Settings → Ratings: save a key, then check it with one lookup.
  Future<void> setRatingsKey({String? omdb, String? tmdb}) async {
    if (omdb != null) await _settings.setOmdbKey(omdb);
    if (tmdb != null) await _settings.setTmdbKey(tmdb);
    _ratingsClient?.close();
    _ratingsClient = null;
    await _ratingsCache.forgetMisses();
    if (omdb != null) omdbKeyStatus = null;
    if (tmdb != null) {
      tmdbKeyStatus = null;
      await _discoverCache.clear();
      unawaited(refreshHomeLists(force: true));
    }
    notifyListeners();
    final client = _ratings;
    if (omdb != null && omdbKey.isNotEmpty && client != null) {
      try {
        // The Shawshank Redemption: on OMDb for as long as OMDb has existed.
        final r = await client.lookup(series: false, imdbId: 'tt0111161');
        omdbKeyStatus = r == null ? 'no answer' : 'works';
      } on RatingsException catch (e) {
        omdbKeyStatus = _keyProblemText(e.problem);
      }
    }
    if (tmdb != null && tmdbKey.isNotEmpty) {
      // Without an OMDb key there is no ratings client; check TMDB anyway.
      final check = client ?? _ratingsClientFactory('', tmdbKey);
      try {
        final id = await check.imdbIdFromTmdb('278', series: false);
        tmdbKeyStatus = id == null ? 'no answer' : 'works';
      } on RatingsException catch (e) {
        tmdbKeyStatus = _keyProblemText(e.problem);
      } finally {
        if (client == null) check.close();
      }
    }
    notifyListeners();
  }

  static String _keyProblemText(RatingsProblem p) => switch (p) {
    RatingsProblem.badKey => 'refused · check the key',
    RatingsProblem.limitReached => 'daily limit reached',
    RatingsProblem.unavailable => "couldn't check · offline?",
  };

  static String _ratingsProblemText(RatingsProblem p) => switch (p) {
    RatingsProblem.badKey => 'Key refused · check Settings → Ratings',
    RatingsProblem.limitReached => 'OMDb daily limit reached · back tomorrow',
    RatingsProblem.unavailable => 'Ratings unavailable right now',
  };

  /// Scores for the title page showing [info]; [isCurrent] says whether
  /// that page is still open when the answer comes back.
  Future<void> _loadDetailRatings(
    VodInfo info, {
    required bool series,
    required bool Function() isCurrent,
  }) async {
    final client = _ratings;
    if (client == null) return;
    final key = RatingsCache.keyFor(info, series: series);
    final cached = await _ratingsCache.get(key);
    if (!isCurrent()) return;
    if (cached != null) {
      detailRatings = cached.ratings;
      notifyListeners();
      return;
    }
    try {
      final r = await client.lookup(
        series: series,
        imdbId: info.imdbId,
        tmdbId: info.tmdbId,
        title: info.bareTitle,
        year: info.year,
      );
      await _ratingsCache.put(key, r);
      if (!isCurrent()) return;
      detailRatings = r;
    } on RatingsException catch (e) {
      debugPrint('sdtv: ratings lookup: $e');
      if (!isCurrent()) return;
      if (e.problem != RatingsProblem.unavailable) {
        detailRatingsNote = _ratingsProblemText(e.problem);
      }
    }
    notifyListeners();
  }

  /// Settings → Display: how big the interface is drawn.
  UiSize get uiSize => _settings.uiSize;

  /// Settings → Display: Standard ↔ Small.
  Future<void> nextUiSize() async {
    await _settings.setUiSize(uiSize.next);
    notifyListeners();
  }

  void _applySubtitlePrefs() {
    externalMpv.userConf =
        mpvSubtitleConf(subtitleMode, subtitleLanguage) +
        mpvAudioConf(audioLanguage);
    externalMpv.sharpLive = livePicture == LivePicture.sharp;
  }

  /// Settings → Player: File default → each language → File default
  /// ([delta] −1 goes the other way).
  Future<void> nextAudioLanguage([int delta = 1]) async {
    final options = <SubtitleLanguage?>[null, ...SubtitleLanguage.all];
    final n = options.length;
    final at = options.indexOf(audioLanguage);
    final next = options[((at + delta) % n + n) % n];
    await _settings.setAudioLanguage(next);
    _applySubtitlePrefs();
    notifyListeners();
  }

  /// Settings → Player: Sharp ↔ Smooth live picture.
  Future<void> toggleLivePicture() async {
    await _settings.setLivePicture(
      livePicture == LivePicture.sharp ? LivePicture.smooth : LivePicture.sharp,
    );
    _applySubtitlePrefs();
    notifyListeners();
  }

  /// Settings → Player: Off ↔ On. Takes effect from the next play.
  Future<void> toggleSubtitleMode() async {
    final next = subtitleMode == SubtitleMode.off
        ? SubtitleMode.on
        : SubtitleMode.off;
    await _settings.setSubtitleMode(next);
    _applySubtitlePrefs();
    notifyListeners();
  }

  /// Settings → Player: step to the next subtitle language.
  Future<void> nextSubtitleLanguage([int delta = 1]) async {
    await _settings.setSubtitleLanguage(subtitleLanguage.step(delta));
    _applySubtitlePrefs();
    notifyListeners();
  }

  /// Real HTTP Xtream provider (not demo, not forced mock, not M3U).
  bool get isLiveProvider => !useDemo && !mockCatalog && !useM3u;

  /// Saved playlists / panels (local; survives sign-out).
  List<SavedSource> get savedSources => _settings.savedSources();

  String? get activeSourceId => _settings.activeSourceId;

  Future<void> removeSavedSource(String id) async {
    await _settings.removeSavedSource(id);
    notifyListeners();
  }

  /// Connect a previously saved source without retyping credentials.
  Future<void> openSavedSource(SavedSource source) async {
    try {
      await stopPlayback(notify: false);
    } catch (_) {}
    switch (source.kind) {
      case SavedSourceKind.demo:
        await connectDemo(save: true);
      case SavedSourceKind.m3u:
        final url = source.m3uUrl?.trim() ?? '';
        if (url.isEmpty) {
          errorMessage = 'Saved M3U has no URL.';
          phase = SessionPhase.login;
          notifyListeners();
          return;
        }
        await connectM3u(url, save: true);
      case SavedSourceKind.xtream:
        final creds = source.credentials;
        if (creds == null) {
          errorMessage = 'Saved Xtream entry is incomplete.';
          phase = SessionPhase.login;
          notifyListeners();
          return;
        }
        await connectRemote(creds, save: true);
    }
  }

  Future<void> _rememberSavedSource(SavedSource source) async {
    try {
      await _settings.upsertSavedSource(source);
    } catch (e) {
      debugPrint('sdtv: upsertSavedSource failed: $e');
    }
  }

  /// Prefs namespace so M3U vs Xtream vs demo don't share stars / hidden cats.
  /// Trailing slashes on server URLs are stripped so save/load scopes match.
  String get favoritesScope {
    if (useDemo || mockCatalog) return 'demo';
    if (useM3u) {
      final u = m3uPlaylistUrl?.trim() ?? '';
      return u.isEmpty ? 'm3u' : 'm3u:$u';
    }
    final creds = _settings.credentials;
    if (creds == null) return 'xtream';
    final base = creds.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return 'xtream:$base|${creds.username.trim()}';
  }

  /// Same scope string as [favoritesScope] (hidden cats share the namespace).
  String get prefsScope => favoritesScope;

  /// Provider categories of [section] as loaded (provider order).
  List<MediaCategory> rawCategoriesFor(GuideSection section) =>
      switch (section) {
        GuideSection.live => categories,
        GuideSection.movies => vodCategories,
        GuideSection.series => seriesCategories,
      };

  static GuideSearchSection _searchSection(GuideSection s) => switch (s) {
    GuideSection.live => GuideSearchSection.live,
    GuideSection.movies => GuideSearchSection.movies,
    GuideSection.series => GuideSearchSection.series,
  };

  /// Prefs scope of a section's category order (Live keeps the old one).
  String _orderScope(GuideSection s) =>
      s == GuideSection.live ? prefsScope : '$prefsScope#${s.name}';

  /// Categories of [section] in the user's order (Settings → Manage
  /// categories). Ones the user never placed keep the provider's order,
  /// after the placed ones.
  List<MediaCategory> orderedCategoriesFor(GuideSection section) {
    final raw = rawCategoriesFor(section);
    final order = _categoryOrders[section] ?? const <String>[];
    if (order.isEmpty) return raw;
    // The guide asks for this many times per frame; sort once per change.
    final cached = _orderedCache[section];
    if (cached != null &&
        identical(cached.raw, raw) &&
        identical(cached.order, order)) {
      return cached.list;
    }
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    final placed = <MediaCategory>[];
    final rest = <MediaCategory>[];
    for (final c in raw) {
      (rank.containsKey(c.categoryId) ? placed : rest).add(c);
    }
    placed.sort((a, b) => rank[a.categoryId]!.compareTo(rank[b.categoryId]!));
    final list = List<MediaCategory>.unmodifiable([...placed, ...rest]);
    _orderedCache[section] = (raw: raw, order: order, list: list);
    return list;
  }

  /// Live categories in the user's order.
  List<MediaCategory> get orderedCategories =>
      orderedCategoriesFor(GuideSection.live);

  final Map<GuideSection, List<String>> _categoryOrders = {};
  final Map<
    GuideSection,
    ({List<MediaCategory> raw, List<String> order, List<MediaCategory> list})
  >
  _orderedCache = {};
  final Set<GuideSection> _unsavedOrders = {};
  Timer? _categoryOrderSave;

  /// Write pending category orders now (leaving Manage categories).
  Future<void> saveCategoryOrderNow() async {
    _categoryOrderSave?.cancel();
    final dirty = _unsavedOrders.toList();
    _unsavedOrders.clear();
    for (final section in dirty) {
      await _settings.setCategoryOrder(
        _orderScope(section),
        _categoryOrders[section] ?? const [],
      );
    }
  }

  /// Move a category of [section] up (delta < 0) or down in the user's
  /// order. Returns its new index in [orderedCategoriesFor], or -1. The
  /// order changes at once (quick repeated presses build on it); saving
  /// runs behind.
  int moveCategory(
    String categoryId,
    int delta, {
    GuideSection section = GuideSection.live,
  }) {
    final ids = [for (final c in orderedCategoriesFor(section)) c.categoryId];
    final from = ids.indexOf(categoryId);
    if (from < 0) return -1;
    final to = (from + delta).clamp(0, ids.length - 1);
    if (to == from) return from;
    ids
      ..removeAt(from)
      ..insert(to, categoryId);
    _categoryOrders[section] = ids;
    _unsavedOrders.add(section);
    notifyListeners();
    // Held ↑↓ moves many times a second: save once the moving stops.
    _categoryOrderSave?.cancel();
    _categoryOrderSave = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(saveCategoryOrderNow()),
    );
    return to;
  }

  /// True when [categoryId] of [section] is hidden from the guide.
  bool isCategoryHiddenIn(GuideSection section, String categoryId) =>
      _hiddenCategoryIds.contains(
        hiddenCategoryKey(_searchSection(section), categoryId),
      );

  /// How many of [section]'s categories are hidden.
  int hiddenCountFor(GuideSection section) => rawCategoriesFor(
    section,
  ).where((c) => isCategoryHiddenIn(section, c.categoryId)).length;

  /// Hide / show a category of any section. Returns true if now hidden.
  Future<bool> toggleCategoryHiddenIn(
    GuideSection section,
    String categoryId,
  ) async {
    if (section == GuideSection.live) {
      return toggleCategoryHidden(categoryId);
    }
    if (categoryId.isEmpty || categoryId == kFavoritesCategoryId) {
      return false;
    }
    final nowHidden = await _settings.toggleHiddenCategoryId(
      prefsScope,
      hiddenCategoryKey(_searchSection(section), categoryId),
    );
    _reloadHiddenCategories();
    if (nowHidden) {
      if (section == GuideSection.movies &&
          selectedVodCategoryId == categoryId) {
        selectedVodCategoryId = kFavoritesCategoryId;
      }
      if (section == GuideSection.series &&
          selectedSeriesCategoryId == categoryId) {
        selectedSeriesCategoryId = kFavoritesCategoryId;
      }
    }
    notifyListeners();
    return nowHidden;
  }

  /// Provider categories that are not hidden (guide list without ★), in
  /// the user's order.
  List<MediaCategory> get visibleCategories => orderedCategories
      .where((c) => !_hiddenCategoryIds.contains(c.categoryId))
      .toList();

  /// Provider categories with ★ Favorites pinned first (hidden cats omitted).
  ///
  /// If last-played sits in a **hidden** category, that category is still
  /// injected once so resume can land on it.
  List<MediaCategory> get browseCategories {
    final fav = const MediaCategory(
      categoryId: kFavoritesCategoryId,
      categoryName: '★ Favorites',
    );
    final visible = visibleCategories;
    final last = lastPlayedCategoryId;
    if (last == null ||
        last.isEmpty ||
        last == kFavoritesCategoryId ||
        !_hiddenCategoryIds.contains(last)) {
      return [fav, ...visible];
    }
    MediaCategory? resumeCat;
    for (final c in categories) {
      if (c.categoryId == last) {
        resumeCat = c;
        break;
      }
    }
    if (resumeCat == null) return [fav, ...visible];
    // Avoid dup if somehow visible.
    if (visible.any((c) => c.categoryId == last)) {
      return [fav, ...visible];
    }
    return [fav, resumeCat, ...visible];
  }

  bool get isFavoritesCategory => selectedCategoryId == kFavoritesCategoryId;

  bool isFavorite(LiveChannel channel) =>
      _favoriteKeys.contains(channel.favoriteKey);

  bool isVodFavorite(VodItem item) => _favoriteKeys.contains(item.favoriteKey);

  bool isSeriesFavorite(SeriesItem item) =>
      _favoriteKeys.contains(item.favoriteKey);

  int get favoriteCount =>
      _favoriteKeys.where(UserLibrary.isLiveFavoriteKey).length;

  int get vodFavoriteCount =>
      _favoriteKeys.where(UserLibrary.isVodFavoriteKey).length;

  int get seriesFavoriteCount =>
      _favoriteKeys.where(UserLibrary.isSeriesFavoriteKey).length;

  /// Hidden categories across Live, Movies and TV Shows.
  int get hiddenCategoryCount => _hiddenCategoryIds.length;

  bool isCategoryHidden(String categoryId) =>
      _hiddenCategoryIds.contains(categoryId);

  void _reloadFavorites() {
    _favoriteKeys = _settings.favoriteKeys(prefsScope);
  }

  void _reloadHiddenCategories() {
    _hiddenCategoryIds = _settings.hiddenCategoryIds(prefsScope).toSet();
  }

  /// Last played (restored on connect for this [prefsScope]).
  String? lastPlayedCategoryId;
  String? lastPlayedFavoriteKey;
  String? lastPlayedName;

  void _reloadGuidePrefs() {
    _reloadFavorites();
    _reloadHiddenCategories();
    // Only on load / playlist change: a pending (unsaved) order must
    // survive hide / show.
    _categoryOrderSave?.cancel();
    _unsavedOrders.clear();
    for (final section in GuideSection.values) {
      _categoryOrders[section] = _settings.categoryOrder(_orderScope(section));
    }
    _reloadLastPlayed();
    _reloadWatched();
  }

  void _reloadWatched() {
    _watchedKeys
      ..clear()
      ..addAll(_settings.watchedKeys(prefsScope));
  }

  /// Reload stars, watched flags, and resume from the local library document.
  ///
  /// A future Continuity pull calls this after [SettingsStore.mergeLibrary]
  /// or [SettingsStore.replaceLibrary].
  void reloadUserLibrary() {
    _reloadGuidePrefs();
    notifyListeners();
  }

  bool isVodWatched(VodItem item) => _watchedKeys.contains(item.favoriteKey);

  /// Keys of everything marked watched (read-only view).
  Set<String> get watchedKeySet => UnmodifiableSetView(_watchedKeys);

  /// Mark a movie (`v:…`) or show (`s:…`) watched or not by hand (Home X,
  /// the title page). The saved spot stays, so unmarking puts it back in
  /// Continue watching where it was.
  Future<void> setTitleWatched(String key, bool watched) async {
    if (key.isEmpty || watched == _watchedKeys.contains(key)) return;
    if (watched) {
      await _settings.addWatchedKey(prefsScope, key);
      _watchedKeys.add(key);
    } else {
      final keys = _settings.watchedKeys(prefsScope)..remove(key);
      await _settings.setWatchedKeys(prefsScope, keys);
      _watchedKeys.remove(key);
    }
    notifyListeners();
  }

  bool isSeriesWatched(SeriesItem item) =>
      _watchedKeys.contains(item.favoriteKey);

  bool isEpisodeWatched(SeriesEpisode ep) =>
      _watchedKeys.contains(ep.progressKey);

  int? lastPlayedStreamId;

  void _reloadLastPlayed() {
    _recentKeys = _settings.recentChannels(prefsScope);
    final m = _settings.lastPlayed(prefsScope);
    lastPlayedCategoryId = m['categoryId'];
    lastPlayedFavoriteKey = m['favoriteKey'];
    lastPlayedName = m['name'];
    lastPlayedStreamId = int.tryParse(m['streamId'] ?? '');
    debugPrint('sdtv: lastPlayed reload scope=$prefsScope → $m');
  }

  /// Persist last played for relaunch (guide category + channel key).
  ///
  /// Saves the **guide column you were in** — so ★ Favorites stays Favorites
  /// on reopen, not a jump into the provider category (e.g. US MOVIES).
  Future<void> rememberLastPlayed(LiveChannel channel) async {
    // Prefer current guide selection (including virtual ★ Favorites).
    // During a watch/zap session this is still the list you started from.
    String catId;
    final sel = selectedCategoryId;
    if (sel == kFavoritesCategoryId) {
      catId = kFavoritesCategoryId;
    } else if (sel != null &&
        sel.isNotEmpty &&
        (sel == kFavoritesCategoryId ||
            categories.any((c) => c.categoryId == sel))) {
      catId = sel;
    } else {
      catId = channel.categoryId.trim();
    }
    if (catId.isEmpty) {
      catId = channel.categoryId.trim();
    }
    lastPlayedCategoryId = catId;
    lastPlayedFavoriteKey = channel.favoriteKey;
    lastPlayedName = channel.name;
    lastPlayedStreamId = channel.streamId;
    debugPrint(
      'sdtv: lastPlayed save scope=$prefsScope cat=$catId '
      'key=${channel.favoriteKey} id=${channel.streamId} name=${channel.name}',
    );
    await _settings.setLastPlayed(
      prefsScope,
      categoryId: catId,
      favoriteKey: channel.favoriteKey,
      name: channel.name,
      streamId: channel.streamId,
    );
  }

  /// Channel for last-played key / name / stream id, if still in the catalog.
  LiveChannel? get lastPlayedChannel {
    final key = lastPlayedFavoriteKey;
    if (key != null && key.isNotEmpty) {
      final byKey = channelForFavoriteKey(key);
      if (byKey != null) return byKey;
    }
    final sid = lastPlayedStreamId;
    if (sid != null && sid != 0) {
      for (final c in allChannels) {
        if (c.streamId == sid) return c;
      }
    }
    final name = lastPlayedName?.trim().toLowerCase();
    if (name == null || name.isEmpty) return null;
    // Prefer match in last category if set.
    final cat = lastPlayedCategoryId;
    for (final c in allChannels) {
      if (c.name.trim().toLowerCase() != name) continue;
      if (cat == null ||
          cat.isEmpty ||
          cat == kFavoritesCategoryId ||
          c.categoryId == cat) {
        return c;
      }
    }
    for (final c in allChannels) {
      if (c.name.trim().toLowerCase() == name) return c;
    }
    return null;
  }

  /// Index of last-played channel in [channelsInCategory], or -1.
  int get lastPlayedChannelIndex {
    final ch = lastPlayedChannel;
    if (ch == null) return -1;
    final list = channelsInCategory;
    final byKey = list.indexWhere((c) => c.favoriteKey == ch.favoriteKey);
    if (byKey >= 0) return byKey;
    return list.indexWhere(
      (c) => c.streamId == ch.streamId && c.name == ch.name,
    );
  }

  /// Align [selectedCategoryId] so last-played channel is in the current list.
  /// Returns true if a resume target was applied.
  bool applyLastPlayedSelection() {
    _reloadLastPlayed();
    final ch = lastPlayedChannel;
    final lastCat = lastPlayedCategoryId;
    debugPrint(
      'sdtv: lastPlayed apply scope=$prefsScope cat=$lastCat '
      'key=$lastPlayedFavoriteKey id=$lastPlayedStreamId name=$lastPlayedName '
      'resolved=${ch?.name} catId=${ch?.categoryId}',
    );
    if (ch == null) {
      if (lastCat != null &&
          lastCat.isNotEmpty &&
          (lastCat == kFavoritesCategoryId ||
              categories.any((c) => c.categoryId == lastCat))) {
        selectedCategoryId = lastCat;
        return true;
      }
      return false;
    }

    // Honor saved guide position first (★ Favorites vs provider category).
    if (lastCat == kFavoritesCategoryId) {
      // Still favorited → resume in ★ Favorites with that channel focused.
      if (isFavorite(ch)) {
        selectedCategoryId = kFavoritesCategoryId;
        return true;
      }
      // Unstarred since last play → fall through to provider category.
    } else if (lastCat != null &&
        lastCat.isNotEmpty &&
        categories.any((c) => c.categoryId == lastCat) &&
        !_hiddenCategoryIds.contains(lastCat)) {
      selectedCategoryId = lastCat;
      return true;
    }

    // Fallbacks: provider category, then any known cat, then favorites if starred.
    if (ch.categoryId.isNotEmpty &&
        categories.any((c) => c.categoryId == ch.categoryId) &&
        !_hiddenCategoryIds.contains(ch.categoryId)) {
      selectedCategoryId = ch.categoryId;
      return true;
    }
    if (isFavorite(ch)) {
      selectedCategoryId = kFavoritesCategoryId;
      return true;
    }
    selectedCategoryId = ch.categoryId;
    return true;
  }

  /// Star / unstar [channel]. Returns true if now favorited.
  Future<bool> toggleFavorite(LiveChannel channel) =>
      toggleFavoriteKey(channel.favoriteKey);

  Future<bool> toggleVodFavorite(VodItem item) =>
      toggleFavoriteKey(item.favoriteKey);

  Future<bool> toggleSeriesFavorite(SeriesItem item) =>
      toggleFavoriteKey(item.favoriteKey);

  Future<bool> toggleFavoriteKey(String key) async {
    final nowFav = await _settings.toggleFavoriteKey(prefsScope, key);
    _reloadFavorites();
    notifyListeners();
    return nowFav;
  }

  /// Hide a provider category from the guide. Cannot hide ★ Favorites.
  /// Returns true if now hidden.
  Future<bool> hideCategory(String categoryId) async {
    if (categoryId.isEmpty || categoryId == kFavoritesCategoryId) {
      return false;
    }
    if (_hiddenCategoryIds.contains(categoryId)) return true;
    final list = _settings.hiddenCategoryIds(prefsScope)..add(categoryId);
    await _settings.setHiddenCategoryIds(prefsScope, list);
    _reloadHiddenCategories();
    _ensureSelectedCategoryVisible();
    notifyListeners();
    return true;
  }

  /// Show a previously hidden category again.
  Future<void> unhideCategory(String categoryId) async {
    if (!_hiddenCategoryIds.contains(categoryId)) return;
    final list = _settings.hiddenCategoryIds(prefsScope)..remove(categoryId);
    await _settings.setHiddenCategoryIds(prefsScope, list);
    _reloadHiddenCategories();
    notifyListeners();
  }

  /// Toggle hidden. Returns true if now hidden.
  Future<bool> toggleCategoryHidden(String categoryId) async {
    if (categoryId.isEmpty || categoryId == kFavoritesCategoryId) {
      return false;
    }
    final nowHidden = await _settings.toggleHiddenCategoryId(
      prefsScope,
      categoryId,
    );
    _reloadHiddenCategories();
    if (nowHidden) {
      _ensureSelectedCategoryVisible();
    }
    notifyListeners();
    return nowHidden;
  }

  /// If current selection was hidden, jump to first visible / favorites.
  void _ensureSelectedCategoryVisible() {
    final id = selectedCategoryId;
    if (id == null || id == kFavoritesCategoryId) return;
    if (!_hiddenCategoryIds.contains(id)) return;
    selectedCategoryId = _defaultCategoryId(categories);
  }

  /// Phase A: fullscreen external mpv for watch sessions.
  final ExternalMpvLauncher externalMpv;

  /// True while [watchChannel] is in flight (before/during external mpv).
  bool _watchInFlight = false;

  /// Channels available for zap during the current external session
  /// (same list as when play started: category or favorites).
  List<LiveChannel> _watchList = const [];
  int _watchIndex = 0;

  /// Live channels watched lately (favorite keys, newest first; saved per
  /// playlist). The head is usually the one playing. Last ch and the
  /// overlay's Recent strip read it.
  List<String> _recentKeys = const [];
  Timer? _recentSettle;

  /// History length kept.
  static const recentChannelsMax = 10;

  /// A channel reached with LB/RB counts once it has played this long, so
  /// zapping past channels doesn't fill the history. Picked directly (guide,
  /// Last ch, Recent) it counts at once.
  static const recentSettle = Duration(seconds: 10);
  DateTime? _lastZapAt;
  DateTime? _lastVolAt;
  bool _zapInFlight = false;

  /// In-player menu (pause chrome). When open, D-pad navigates the menu
  /// instead of volume/channel — like focusing a video player's control bar.
  bool watchMenuOpen = false;
  int watchMenuIndex = 0;

  /// True when the menu is the stall/error sheet (Retry / Back), not pause.
  bool watchStallOpen = false;

  WatchMenuModel? _watchMenuModel;

  /// Message the HUD shows on the video right now, or null.
  HudToast? hudToast;
  Timer? _hudToastTimer;

  bool _showHudToast(
    String text, {
    int durationMs = 2000,
    double? level,
    String? icon,
  }) {
    hudToast = HudToast(text: text, icon: icon, level: level);
    _hudToastTimer?.cancel();
    _hudToastTimer = Timer(
      Duration(milliseconds: durationMs.clamp(600, 6000)),
      () {
        hudToast = null;
        notifyListeners();
      },
    );
    notifyListeners();
    return true;
  }

  /// The open pause / stall menu for the HUD to draw, or null when closed.
  WatchMenuModel? get watchMenuModel =>
      isWatchMenuActive ? _watchMenuModel : null;

  Timer? _stallWatch;
  DateTime? _stallSince;
  double? _lastStallPos;
  bool _sawPlaybackClock = false;
  String? _stallKind;
  static const _stallAfter = Duration(seconds: 15);

  /// Short EPG cache (streamId → listing). Cleared on source switch / sign-out.
  final Map<int, ShortEpg> _shortEpgCache = {};
  static const _shortEpgTtl = Duration(minutes: 12);
  final Map<int, ShortEpg> _fullEpgCache = {};

  /// Channels whose guide request failed recently: don't ask again until
  /// then (the guide prefetches on every move).
  final Map<int, DateTime> _epgFailedUntil = {};

  /// The panel answered 503 (busy / rate-limited): no guide requests at all
  /// until then, so the panel has room to start streams.
  DateTime? _epgPanelBusyUntil;

  static const _epgRetryAfter = Duration(minutes: 2);
  static const _epgBusyPause = Duration(seconds: 30);

  /// True when a guide request for [id] should be skipped for now.
  bool _epgBackingOff(int id) {
    final now = DateTime.now();
    final busy = _epgPanelBusyUntil;
    if (busy != null && now.isBefore(busy)) return true;
    final until = _epgFailedUntil[id];
    return until != null && now.isBefore(until);
  }

  void _noteEpgFailure(int id, Object e) {
    final now = DateTime.now();
    _epgFailedUntil[id] = now.add(_epgRetryAfter);
    if (e is XtreamException && e.statusCode == 503) {
      _epgPanelBusyUntil = now.add(_epgBusyPause);
    }
  }

  /// Guide refresh policy. Cached listings are shown whatever their age;
  /// these only decide when to ask the panel again.
  static const _epgRefreshAfter = Duration(hours: 6);
  static const _epgRefreshWhenEndsWithin = Duration(hours: 4);
  static const _epgEmptyRetryAfter = Duration(hours: 1);
  int _miniGuideGen = 0;

  /// Bumped on source switch so late answers from the old panel are dropped.
  int _epgGen = 0;
  final Map<int, Future<ShortEpg?>> _fullEpgInflight = {};

  /// Order of rows in the watch menu OSD.
  static const watchMenuItems = <String>[
    'resume',
    'subtitles',
    'audio',
    'mute',
    'guide',
    'exit',
  ];

  /// Quits the whole app (the page's Exit). Set by the page; the watch
  /// menu's Exit sdtv calls it after leaving playback.
  Future<void> Function()? onExitApp;

  static const _stallMenuItems = <String>['retry', 'guide'];

  List<String> get _vodMenuItems => [
    'resume',
    'seekBack',
    'seekFwd',
    'subtitles',
    if (openSubtitlesKey.isNotEmpty) 'subOther',
    'audio',
    'mute',
    'guide',
    'exit',
  ];

  Timer? _vodProgressWatch;
  bool _seriesAdvanceInFlight = false;
  bool _seriesEndHintShown = false;
  DateTime? _lastSeriesAdvanceAt;

  /// External watch session active (mpv running or handoff in progress).
  ///
  /// Use for **player** pad routing (pause/quit/zap/vol). Do **not** freeze
  /// the whole browse UI with this — menu / Cancel must always work.
  bool get isWatchingExternal => _watchInFlight || externalMpv.isRunning;

  /// Docked mid-session with Gamescope still at handheld nest size.
  /// Full sdtv relaunch from Steam is required for Native TV resolution.
  bool get needsAppRestartForFullDisplay =>
      externalMpv.needsAppRestartForFullDisplay;

  void clearDisplayRestartHint() {
    externalMpv.needsAppRestartForFullDisplay = false;
  }

  /// True when pad should drive the watch menu, not zap/volume.
  bool get isWatchMenuActive => isWatchingExternal && watchMenuOpen;

  bool get moviesAvailable =>
      !useM3u || mockCatalog || useDemo || vodCategories.isNotEmpty;

  bool get seriesAvailable =>
      !useM3u || mockCatalog || useDemo || seriesCategories.isNotEmpty;

  List<MediaCategory> get browseVodCategories {
    final visible = orderedCategoriesFor(GuideSection.movies)
        .where((c) => !isCategoryHiddenIn(GuideSection.movies, c.categoryId))
        .toList();
    const fav = MediaCategory(
      categoryId: kFavoritesCategoryId,
      categoryName: '★ Favorites',
    );
    return [fav, ...visible];
  }

  int vodResumeSeconds(VodItem item) =>
      _settings.vodProgressSeconds(prefsScope, item.favoriteKey);

  List<MediaCategory> get browseSeriesCategories {
    final visible = orderedCategoriesFor(GuideSection.series)
        .where((c) => !isCategoryHiddenIn(GuideSection.series, c.categoryId))
        .toList();
    const fav = MediaCategory(
      categoryId: kFavoritesCategoryId,
      categoryName: '★ Favorites',
    );
    return [fav, ...visible];
  }

  List<SeriesItem> get seriesInCategory {
    final id = selectedSeriesCategoryId;
    if (id == kFavoritesCategoryId) {
      final byKey = <String, SeriesItem>{
        for (final s in allSeries) s.favoriteKey: s,
      };
      final out = <SeriesItem>[];
      final seen = <String>{};
      for (final k in _favoriteKeys) {
        if (!UserLibrary.isSeriesFavoriteKey(k)) continue;
        final s = byKey[k];
        if (s == null || !seen.add(s.favoriteKey)) continue;
        out.add(s);
      }
      return out;
    }
    if (id == null || id.isEmpty) return allSeries;
    return allSeries.where((s) => s.categoryId == id).toList();
  }

  List<VodItem> get vodInCategory {
    final id = selectedVodCategoryId;
    if (id == kFavoritesCategoryId) {
      final byKey = <String, VodItem>{for (final v in allVod) v.favoriteKey: v};
      final out = <VodItem>[];
      final seen = <String>{};
      for (final k in _favoriteKeys) {
        if (!UserLibrary.isVodFavoriteKey(k)) continue;
        final v = byKey[k];
        if (v == null || !seen.add(v.favoriteKey)) continue;
        out.add(v);
      }
      return out;
    }
    if (id == null || id.isEmpty) return allVod;
    return allVod.where((v) => v.categoryId == id).toList();
  }

  String get _nowPlayingLabel {
    final ep = nowPlayingEpisode;
    final show = nowPlayingSeries;
    if (ep != null && show != null) {
      return '${show.name}  S${ep.season}E${ep.episodeNum}';
    }
    final vod = nowPlayingVod;
    if (vod != null) return vod.name;
    final ch = nowPlaying;
    if (ch == null) return watchingVod ? 'Movie' : 'Live';
    return ch.num > 0 ? '${ch.num}. ${ch.name}' : ch.name;
  }

  /// A while watching: open menu (and pause), or confirm menu row.
  Future<void> watchActivate() async {
    if (!isWatchingExternal) return;
    if (watchMenuOpen) {
      await watchMenuConfirm();
    } else {
      await watchOpenMenu();
    }
  }

  /// Legacy name — same as [watchActivate].
  Future<void> watchCyclePause() => watchActivate();

  /// Open navigable pause menu (pauses playback).
  Future<void> watchOpenMenu() async {
    if (!isWatchingExternal) return;
    // Cancel in-flight mini-guide so "No EPG…" cannot overwrite the menu.
    _miniGuideGen++;
    watchMenuOpen = true;
    watchMenuIndex = 0;
    _watchMenuModel = null;
    notifyListeners();
    // The bitmap HUD swaps its own layers. Only the text fallback needs the
    // chrome bitmap dropped first, or it stays on top of the text.
    if (!externalMpv.playbackBitmapHud) await externalMpv.hideBitmapOverlay();
    // Live IPTV: do **not** enable mpv OSC — its seek bar rewinds the live
    // cache (old segment / wrong audio). Text menu only.
    await externalMpv.setOscVisible(false);
    await externalMpv.setPaused(true);
    // Recover audio if a previous menu pass left aid=no (silent channel).
    await externalMpv.ensureAudioOn();
    await _paintWatchMenu();
    notifyListeners();
  }

  /// Close menu. [resume] unpauses at the **live edge** (reload), not old buffer.
  Future<void> watchCloseMenu({bool resume = false}) async {
    if (!isWatchingExternal) return;
    watchMenuOpen = false;
    watchStallOpen = false;
    watchMenuIndex = 0;
    await externalMpv.setOscVisible(false);
    if (resume) {
      if (watchingVod) {
        await externalMpv.setPaused(false);
      } else {
        // Pausing live HLS/TS keeps a sliding window; unpause alone often
        // continues mid-buffer (loops older segment, weird audio). Jump to edge.
        notifyListeners(); // close the menu now; the reload can take seconds
        final ch = nowPlaying;
        if (await _reloadLiveEdge()) {
          unawaited(
            showMiniGuide(
              channel: ch,
              channelLineFirst: false,
              durationMs: 3500,
            ),
          );
        } else if (isWatchingExternal) {
          await _openStallMenu();
        }
      }
    } else {
      await externalMpv.hideChromeOverlay();
      await externalMpv.showLiveBanner(
        title: watchingVod ? _nowPlayingLabel : _nowPlayingLabel,
        nowLine: 'Paused',
        hint: watchingVod
            ? 'A menu  ·  B title  ·  ←→ seek'
            : 'A menu  ·  B guide  ·  LB/RB ch  ·  ↑↓ vol',
        durationMs: 2500,
      );
    }
    notifyListeners();
  }

  Future<void> watchMenuMove(int delta) async {
    if (!isWatchMenuActive) return;
    final items = watchStallOpen
        ? _stallMenuItems
        : (watchingVod ? _vodMenuItems : watchMenuItems);
    final n = items.length;
    watchMenuIndex = (watchMenuIndex + delta) % n;
    if (watchMenuIndex < 0) watchMenuIndex += n;
    await _paintWatchMenu();
    notifyListeners();
  }

  /// ←/→ on a row: cycle value (subs / audio) or no-op.
  Future<void> watchMenuAdjust(int delta) async {
    if (!isWatchMenuActive || watchStallOpen) return;
    if (watchingVod) {
      await externalMpv.seekBy(Duration(seconds: delta > 0 ? 10 : -10));
      await _paintWatchMenu();
      return;
    }
    final id = watchMenuItems[watchMenuIndex];
    switch (id) {
      case 'subtitles':
        if (delta != 0) await externalMpv.cycleSubtitleTrack();
      case 'audio':
        if (delta != 0) {
          await externalMpv.cycleAudioTrack(direction: delta > 0 ? 1 : -1);
        }
      case 'mute':
        await externalMpv.cycleMute();
      default:
        break;
    }
    await _paintWatchMenu();
  }

  Future<void> watchMenuConfirm() async {
    if (!isWatchMenuActive) return;
    if (watchStallOpen) {
      final id =
          _stallMenuItems[watchMenuIndex.clamp(0, _stallMenuItems.length - 1)];
      if (id == 'retry') {
        await watchRetryStream();
      } else {
        await watchQuit();
      }
      return;
    }
    final items = watchingVod ? _vodMenuItems : watchMenuItems;
    final id = items[watchMenuIndex.clamp(0, items.length - 1)];
    switch (id) {
      case 'resume':
        await externalMpv.ensureAudioOn();
        await watchCloseMenu(resume: true);
      case 'seekBack':
        await externalMpv.seekBy(const Duration(seconds: -10));
        await _paintWatchMenu();
      case 'seekFwd':
        await externalMpv.seekBy(const Duration(seconds: 10));
        await _paintWatchMenu();
      case 'subtitles':
        await watchCcPressed();
        await _paintWatchMenu();
      case 'subOther':
        // Close first: the menu hides the messages the search shows.
        await watchCloseMenu(resume: true);
        await watchFindSubtitles(another: true);
      case 'audio':
        await externalMpv.cycleAudioTrack();
        await _paintWatchMenu();
      case 'mute':
        await externalMpv.cycleMute();
        await _paintWatchMenu();
      case 'guide':
        await watchQuit();
      case 'exit':
        // Save the place in a movie / episode and stop mpv, then quit.
        try {
          await watchQuit().timeout(const Duration(seconds: 2));
        } catch (e) {
          debugPrint('sdtv: quit before exit: $e');
        }
        await onExitApp?.call();
      default:
        break;
    }
  }

  Future<void> _paintWatchMenu() async {
    if (watchStallOpen) {
      await _paintStallMenu();
      return;
    }
    if (watchingVod) {
      await _paintVodMenu();
      return;
    }
    final sub = await externalMpv.subtitleLabel();
    final aud = await externalMpv.audioLabel();
    final muted = await externalMpv.getProperty('mute');
    final muteLabel = (muted == true || muted == 'yes') ? 'On' : 'Off';

    await _showMenu(
      WatchMenuModel(
        title: _nowPlayingLabel,
        live: true,
        selected: watchMenuIndex,
        hint: '↑↓ move  ·  ←→ change  ·  A select  ·  B close',
        rows: [
          const WatchMenuRow('resume', 'Resume'),
          WatchMenuRow('subtitles', 'Subtitles', value: sub, adjustable: true),
          WatchMenuRow('audio', 'Audio', value: aud, adjustable: true),
          WatchMenuRow('mute', 'Mute', value: muteLabel, adjustable: true),
          const WatchMenuRow('guide', 'Back to guide'),
          const WatchMenuRow('exit', 'Exit sdtv'),
        ],
      ),
    );
  }

  /// Start / zap / retry failures open the same error menu as a stall, so
  /// Retry and Back are one press away instead of a block of text.
  Future<bool> _showPlaybackErrorMenu(String? _) async {
    if (!isWatchingExternal) return false;
    _stallKind = null; // classify from the mpv log (E403, E-TMO, …)
    await _openStallMenu();
    return watchStallOpen;
  }

  /// LB/RB on the error menu: leave it and try the neighbouring channel.
  Future<void> watchZapFromError(int delta) async {
    if (!watchStallOpen || watchingVod) return;
    watchMenuOpen = false;
    watchStallOpen = false;
    watchMenuIndex = 0;
    notifyListeners();
    await watchChannelAdjacent(delta);
  }

  Future<void> _paintStallMenu() async {
    final err = externalMpv.playError(stallKind: _stallKind);
    await _showMenu(
      WatchMenuModel(
        title: _nowPlayingLabel,
        errorCode: err.code,
        errorMessage: err.message,
        selected: watchMenuIndex.clamp(0, 1),
        hint: watchingVod
            ? 'A select  ·  B close'
            : 'A select  ·  B close  ·  LB/RB channel',
        rows: const [
          WatchMenuRow('retry', 'Retry'),
          WatchMenuRow('guide', 'Back to guide'),
        ],
      ),
    );
  }

  /// Hands [model] to the bitmap HUD, or paints the ASS text fallback when
  /// that HUD is not running.
  Future<void> _showMenu(WatchMenuModel model) async {
    _watchMenuModel = model;
    if (externalMpv.playbackBitmapHud) {
      notifyListeners();
      return;
    }
    final title = model.isError
        ? '${model.errorCode}  ${model.errorMessage}\n${model.title}'
        : model.title;
    final rows = [for (final r in model.rows) r.plain];
    await externalMpv.showChromeOverlay(
      watchMenuAss(
        title: title,
        rows: rows,
        selected: model.selected,
        timeLine: model.timeLine,
        progress: model.progress,
        live: model.live,
        hint: model.hint,
      ),
      fallbackText: watchMenuPlain(
        title: title,
        rows: rows,
        selected: model.selected,
        timeLine: model.timeLine,
        progress: model.progress,
        live: model.live,
        hint: model.hint,
      ),
    );
  }

  static String _fmtDur(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (h > 0) return '$h:$m:$s';
    return '$m:$s';
  }

  Future<void> _paintVodMenu() async {
    final pos = await externalMpv.timePos();
    final dur = await externalMpv.duration();
    final sub = await externalMpv.subtitleLabel();
    final aud = await externalMpv.audioLabel();
    final muted = await externalMpv.getProperty('mute');
    final muteLabel = (muted == true || muted == 'yes') ? 'On' : 'Off';
    final timeLine = dur.inSeconds > 0
        ? '${_fmtDur(pos)} / ${_fmtDur(dur)}'
        : _fmtDur(pos);
    final progress = dur.inSeconds > 0 ? pos.inSeconds / dur.inSeconds : 0.0;
    await _showMenu(
      WatchMenuModel(
        title: _nowPlayingLabel,
        selected: watchMenuIndex,
        timeLine: timeLine,
        progress: progress,
        hint: '↑↓ move  ·  A select  ·  ←→ seek  ·  B back',
        rows: [
          const WatchMenuRow('resume', 'Resume'),
          const WatchMenuRow('seekBack', '−10 seconds'),
          const WatchMenuRow('seekFwd', '+10 seconds'),
          WatchMenuRow('subtitles', 'Subtitles', value: sub),
          if (openSubtitlesKey.isNotEmpty)
            const WatchMenuRow(
              'subOther',
              'Other subtitles',
              value: 'OpenSubtitles',
            ),
          WatchMenuRow('audio', 'Audio', value: aud),
          WatchMenuRow('mute', 'Mute', value: muteLabel),
          const WatchMenuRow('guide', 'Back to movies'),
          const WatchMenuRow('exit', 'Exit sdtv'),
        ],
      ),
    );
  }

  Timer? _vodHudKick;

  void _startVodProgressWatch({bool hud = true}) {
    _stopVodProgressWatch();
    _vodProgressWatch = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_saveVodProgress());
    });
    if (!hud) return;
    _vodHudKick?.cancel();
    _vodHudKick = Timer(const Duration(milliseconds: 1400), () {
      unawaited(_showVodPlayingHud());
    });
  }

  void _stopVodProgressWatch() {
    _vodProgressWatch?.cancel();
    _vodProgressWatch = null;
    _vodHudKick?.cancel();
    _vodHudKick = null;
  }

  Future<void> _showVodPlayingHud() async {
    if (!watchingVod || !isWatchingExternal || watchMenuOpen) return;
    try {
      final pos = await externalMpv.timePos();
      final dur = await externalMpv.duration();
      await externalMpv.showVodHud(
        title: _nowPlayingLabel,
        position: pos,
        duration: dur,
        durationMs: 2800,
      );
    } catch (_) {}
  }

  Future<void> _saveVodProgress() async {
    if (!watchingVod) return;
    // After mpv exits, IPC reads 0 and used to *erase* a real resume.
    if (!externalMpv.isRunning) return;
    final Duration pos;
    final Duration reportedDur;
    try {
      pos = await externalMpv.timePos();
      reportedDur = await externalMpv.duration();
    } catch (e) {
      debugPrint('sdtv: vod progress save: $e');
      return;
    }
    if (pos.inSeconds <= kVodResumeMinSeconds) return;
    try {
      final mpvDur = reportedDur;
      final ep = nowPlayingEpisode;
      final show = nowPlayingSeries;
      if (ep != null) {
        final dur = vodEffectiveDuration(
          positionSecs: pos.inSeconds,
          mpvDurationSecs: mpvDur.inSeconds,
          catalogDurationSecs: ep.durationSecs,
        );
        final finished = vodReachedEnd(pos.inSeconds, dur);
        final showKey = (finished && show != null && _seriesCompleteAfter(ep))
            ? show.favoriteKey
            : '';
        await _settings.saveWatchProgress(
          prefsScope,
          progressKey: ep.progressKey,
          positionSeconds: pos.inSeconds,
          finished: finished,
          alsoWatched: showKey.isEmpty ? const [] : [showKey],
          seriesId: show == null ? '' : '${show.seriesId}',
          episodeId: ep.id,
          season: ep.season,
          episodeNum: ep.episodeNum,
        );
        if (finished) {
          _watchedKeys.add(ep.progressKey);
          if (showKey.isNotEmpty) _watchedKeys.add(showKey);
        }
        debugPrint(
          'sdtv: vod progress ep=${ep.progressKey} '
          '${pos.inSeconds}s dur=$dur finished=$finished',
        );
        return;
      }
      final item = nowPlayingVod;
      if (item == null) return;
      final catalogDur = vodDetail?.durationSecs ?? item.durationSecs;
      final dur = vodEffectiveDuration(
        positionSecs: pos.inSeconds,
        mpvDurationSecs: mpvDur.inSeconds,
        catalogDurationSecs: catalogDur,
      );
      final finished = vodReachedEnd(pos.inSeconds, dur);
      await _settings.saveWatchProgress(
        prefsScope,
        progressKey: item.favoriteKey,
        positionSeconds: pos.inSeconds,
        finished: finished,
      );
      if (finished) _watchedKeys.add(item.favoriteKey);
      debugPrint(
        'sdtv: vod progress ${item.favoriteKey} '
        '${pos.inSeconds}s dur=$dur finished=$finished',
      );
    } catch (e) {
      debugPrint('sdtv: vod progress save: $e');
    }
  }

  /// True when every loaded episode is watched, treating [justFinished]
  /// as watched even before the set is updated.
  bool _seriesCompleteAfter(SeriesEpisode justFinished) {
    final cat = seriesCatalog;
    if (cat == null) return false;
    var any = false;
    for (final season in cat.seasons) {
      for (final ep in season.episodes) {
        any = true;
        if (ep.progressKey == justFinished.progressKey) continue;
        if (!_watchedKeys.contains(ep.progressKey)) return false;
      }
    }
    return any;
  }

  Future<void> seekVodBy(Duration delta) async {
    if (!watchingVod || !isWatchingExternal) return;
    await externalMpv.seekBy(delta);
    if (watchMenuOpen) return;
    try {
      final pos = await externalMpv.timePos();
      final dur = await externalMpv.duration();
      await externalMpv.showVodHud(
        title: _nowPlayingLabel,
        position: pos,
        duration: dur,
      );
    } catch (_) {}
  }

  void _startStallWatch() {
    _stopStallWatch();
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    _stallKind = null;
    _stallWatch = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_pollStall());
    });
  }

  void _stopStallWatch() {
    _stallWatch?.cancel();
    _stallWatch = null;
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
  }

  Future<void> _pollStall() async {
    if (!isWatchingExternal || !externalMpv.isRunning) return;
    if (_seriesAdvanceInFlight) return;
    if (await _tryAdvanceSeriesEpisode()) return;
    if (watchStallOpen) {
      if (await _playbackRecovered()) {
        debugPrint('sdtv: playback recovered — closing the error card');
        _closeStallCard();
        return;
      }
      // Keep the error OSD from timing out.
      if (_stallSince != null &&
          DateTime.now().difference(_stallSince!) >
              const Duration(seconds: 8)) {
        _stallSince = DateTime.now();
        await _paintStallMenu();
      }
      return;
    }
    if (watchMenuOpen ||
        _zapInFlight ||
        _seriesAdvanceInFlight ||
        externalMpv.startCheckInFlight) {
      _stallSince = null;
      return;
    }

    final stalled = await _looksStalled();
    if (!stalled) {
      _stallSince = null;
      return;
    }
    _stallSince ??= DateTime.now();
    if (DateTime.now().difference(_stallSince!) < _stallAfter) return;
    await _openStallMenu();
  }

  Future<bool> _looksStalled() async {
    if (await externalMpv.isPaused()) return false;

    final cache = await externalMpv.getProperty('paused-for-cache');
    if (cache == true || cache == 'yes') {
      _stallKind = 'cache';
      return true;
    }

    final eof = await externalMpv.getProperty('eof-reached');
    if (eof == true || eof == 'yes') {
      _stallKind = 'eof';
      return true;
    }

    final idle = await externalMpv.getProperty('idle-active');
    if (idle == true || idle == 'yes') {
      _stallKind = 'idle';
      return true;
    }

    final coreIdle = await externalMpv.getProperty('core-idle');
    if (coreIdle == true || coreIdle == 'yes') {
      _stallKind = 'core-idle';
      return true;
    }

    final raw = await externalMpv.getProperty('time-pos');
    final pos = raw is num ? raw.toDouble() : double.tryParse('$raw');
    if (pos != null) {
      final last = _lastStallPos;
      _lastStallPos = pos;
      if (last == null) return false;
      if ((pos - last).abs() >= 0.35) {
        _sawPlaybackClock = true;
        return false;
      }
      // Many live feeds report a frozen clock while video is fine.
      // Only treat a stuck clock as death after we have seen it move.
      if (_sawPlaybackClock) {
        _stallKind = 'clock';
        return true;
      }
      return false;
    }
    return false;
  }

  /// Close the error card and keep watching (B, or playback recovered).
  void _closeStallCard() {
    if (!watchStallOpen) return;
    watchMenuOpen = false;
    watchStallOpen = false;
    watchMenuIndex = 0;
    _stallSince = null;
    _lastStallPos = null;
    _recoverPos = null;
    _recoverTicks = 0;
    notifyListeners();
  }

  double? _recoverPos;
  int _recoverTicks = 0;

  /// The play position moved forward on two polls in a row (~2s): the
  /// stream is playing again behind the error card.
  Future<bool> _playbackRecovered() async {
    final raw = await externalMpv.getProperty('time-pos');
    final pos = raw is num ? raw.toDouble() : null;
    final prev = _recoverPos;
    _recoverPos = pos;
    if (pos == null || prev == null || pos - prev < 0.35) {
      _recoverTicks = 0;
      return false;
    }
    return ++_recoverTicks >= 2;
  }

  Future<void> _openStallMenu() async {
    if (!isWatchingExternal || watchMenuOpen) return;
    _recoverPos = null;
    _recoverTicks = 0;
    debugPrint('sdtv: stream stall ≥${_stallAfter.inSeconds}s — error menu');
    _miniGuideGen++;
    watchMenuOpen = true;
    watchStallOpen = true;
    watchMenuIndex = 0;
    _watchMenuModel = null;
    notifyListeners();
    if (!externalMpv.playbackBitmapHud) await externalMpv.hideBitmapOverlay();
    await externalMpv.setOscVisible(false);
    await _paintStallMenu();
    notifyListeners();
  }

  /// Reload the live channel at its edge and wait for it to start, like a
  /// fresh play: same-URL reload, then the HLS fallback. Used by Retry and by
  /// resuming a paused live channel.
  ///
  /// The start check matters: while it runs, the stall watch treats an idle
  /// mpv as "still connecting". Without it, a reload that takes a few seconds
  /// to connect (common: some panels hang the first request for a channel)
  /// looked like a stall, because the clock had moved before the pause, and
  /// opened the error card on every resume.
  Future<bool> _reloadLiveEdge() async {
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    final ch = nowPlaying;
    await externalMpv.resumeLiveEdge(title: _nowPlayingLabel);
    final fallback = ch == null ? null : resolvePlayUriFallback(ch);
    return externalMpv.ensureHealthyOrShowError(
      fallback,
      title: _nowPlayingLabel,
    );
  }

  /// Reload the current live URL (or HLS fallback) after a stall.
  Future<void> watchRetryStream() async {
    if (!isWatchingExternal) return;
    watchStallOpen = false;
    watchMenuOpen = false;
    watchMenuIndex = 0;
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    notifyListeners();

    final ch = nowPlaying;
    await externalMpv.showText('Retrying…', durationMs: 1500);
    final ok = await _reloadLiveEdge();
    if (ok) {
      unawaited(
        showMiniGuide(channel: ch, channelLineFirst: false, durationMs: 3000),
      );
    } else if (isWatchingExternal) {
      await _openStallMenu();
    }
  }

  /// B while watching: dismiss the pause list or the error card and keep
  /// playing; B again leaves. A stream that is really stuck brings the
  /// error card back through the stall watch.
  Future<void> watchBack() async {
    if (!isWatchingExternal) return;
    if (watchStallOpen) {
      _closeStallCard();
      return;
    }
    if (watchMenuOpen) {
      await watchCloseMenu(resume: true);
      return;
    }
    await watchQuit();
  }

  /// Quit external mpv and return to guide (B while watching, menu closed).
  Future<void> watchQuit() async {
    if (!isWatchingExternal) return;
    debugPrint('sdtv: watchQuit');
    if (watchingVod) {
      await _saveVodProgress();
    }
    _stopStallWatch();
    watchMenuOpen = false;
    watchStallOpen = false;
    watchMenuIndex = 0;
    await externalMpv.quit();
    // exitCode path clears _watchInFlight; if kill raced, force-clear.
    if (_watchInFlight && !externalMpv.isRunning) {
      _watchInFlight = false;
      nowPlaying = null;
      _watchList = const [];
      notifyListeners();
    }
  }

  /// Channel ± within the current watch list (LB/RB, ←/→, PgUp/PgDn).
  ///
  /// TiviMate-style: try `.ts` then `.m3u8` on **this** channel only.
  /// On failure, **stay** and show an error (HTTP 403, etc.) — no auto-skip.
  Future<void> watchChannelAdjacent(int delta) async {
    if (watchingVod) {
      await seekVodBy(Duration(seconds: delta > 0 ? 10 : -10));
      return;
    }
    if (!isWatchingExternal || _watchList.isEmpty) return;
    if (watchMenuOpen) return; // menu / stall owns the pad
    if (_zapInFlight) return;
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    final now = DateTime.now();
    if (_lastZapAt != null &&
        now.difference(_lastZapAt!) < const Duration(milliseconds: 280)) {
      return;
    }
    _lastZapAt = now;

    if (_watchList.length == 1) {
      final only = _watchList[0];
      final healthy = await _zapLoadChannel(only, announce: '→');
      if (healthy) {
        unawaited(
          showMiniGuide(channel: only, prefix: '→', channelLineFirst: false),
        );
      }
      return;
    }

    var i = (_watchIndex + delta) % _watchList.length;
    if (i < 0) i += _watchList.length;
    if (i == _watchIndex) return;
    await _zapToIndex(i, settle: true);
  }

  /// Put [ch] at the head of the history: now, or after [recentSettle] if
  /// it's still playing then ([settle]: reached with LB/RB).
  void _noteChannel(LiveChannel ch, {bool settle = false}) {
    _recentSettle?.cancel();
    void add() {
      final k = ch.favoriteKey;
      if (k.isEmpty) return;
      if (_recentKeys.isNotEmpty && _recentKeys.first == k) return;
      _recentKeys = [
        k,
        ..._recentKeys.where((x) => x != k),
      ].take(recentChannelsMax).toList(growable: false);
      unawaited(_settings.setRecentChannels(prefsScope, _recentKeys));
      notifyListeners();
    }

    if (!settle) {
      add();
      return;
    }
    _recentSettle = Timer(recentSettle, () {
      if (isWatchingExternal && nowPlaying?.favoriteKey == ch.favoriteKey) {
        add();
      }
    });
  }

  /// Settings → Player → Recent channels.
  RecentChannelsStyle get recentChannelsStyle => _settings.recentChannelsStyle;

  Future<void> nextRecentChannelsStyle() async {
    await _settings.setRecentChannelsStyle(recentChannelsStyle.next);
    notifyListeners();
  }

  /// Settings → Player → Previous channel button.
  LastChannelButton get lastChannelButton => _settings.lastChannelButton;

  Future<void> stepLastChannelButton(int delta) async {
    await _settings.setLastChannelButton(lastChannelButton.step(delta));
    notifyListeners();
  }

  /// Channels watched lately, newest first, without the one playing.
  List<LiveChannel> get recentChannels {
    final now = nowPlaying?.favoriteKey;
    final out = <LiveChannel>[];
    for (final k in _recentKeys) {
      if (k == now) continue;
      final ch = channelForFavoriteKey(k);
      if (ch != null) out.add(ch);
    }
    return out;
  }

  /// The channel watched before this one (any category, any day), for
  /// Last ch and the previous-channel button.
  LiveChannel? get lastChannel {
    final r = recentChannels;
    return r.isEmpty ? null : r.first;
  }

  /// A previous channel exists to flip back to (live only).
  bool get hasLastChannel => !watchingVod && lastChannel != null;

  /// Flip to the channel watched before this one; again flips back.
  Future<void> watchLastChannel() async {
    final ch = lastChannel;
    if (ch != null) await watchJumpTo(ch);
  }

  /// While watching live, switch straight to [ch] (Last ch, Recent). LB/RB
  /// then step through its list: the one playing now if it's in it, else
  /// its category.
  Future<void> watchJumpTo(LiveChannel ch) async {
    if (!isWatchingExternal || watchingVod) return;
    if (watchMenuOpen || _zapInFlight) return;
    final now = DateTime.now();
    if (_lastZapAt != null &&
        now.difference(_lastZapAt!) < const Duration(milliseconds: 280)) {
      return;
    }
    _lastZapAt = now;
    _stallSince = null;
    _lastStallPos = null;
    _sawPlaybackClock = false;
    // Leaving on purpose: the one playing counts, however briefly it played
    // (flipping between two games inside 10s keeps both).
    final current = nowPlaying;
    if (current != null) _noteChannel(current);
    var i = _watchList.indexWhere((c) => c.favoriteKey == ch.favoriteKey);
    if (i < 0) {
      final list = [
        for (final c in allChannels)
          if (c.categoryId == ch.categoryId && resolvePlayUri(c) != null) c,
      ];
      i = list.indexWhere((c) => c.favoriteKey == ch.favoriteKey);
      if (i < 0) {
        list.insert(0, ch);
        i = 0;
      }
      _watchList = list;
    }
    await _zapToIndex(i);
  }

  Future<void> _zapToIndex(int i, {bool settle = false}) async {
    final ch = _watchList[i];
    _watchIndex = i;
    nowPlaying = ch;
    notifyListeners();

    _zapInFlight = true;
    try {
      final healthy = await _zapLoadChannel(ch, announce: '→');
      if (healthy) {
        unawaited(rememberLastPlayed(ch));
        _noteChannel(ch, settle: settle);
        // Mini guide (now/next) — channel name already shown during load.
        unawaited(
          showMiniGuide(channel: ch, prefix: '→', channelLineFirst: false),
        );
      }
      // If not healthy, we already showed an error OSD and stay on this channel.
    } finally {
      _zapInFlight = false;
    }
  }

  /// Load one channel during zap: primary URL, then HLS; fail-and-stay on error.
  Future<bool> _zapLoadChannel(
    LiveChannel ch, {
    required String announce,
  }) async {
    final uri = resolvePlayUri(ch);
    final label = ch.num > 0 ? '${ch.num}. ${ch.name}' : ch.name;
    if (uri == null) {
      await externalMpv.showText(
        'No URL\n$label\nB guide · LB/RB other channel',
        durationMs: 4000,
      );
      return false;
    }

    final fallback = resolvePlayUriFallback(ch);
    externalMpv.clearRecentLog();
    // Brief channel name while stream loads. The bitmap HUD shows the title
    // itself, so a text flash would sit in the transparent middle.
    if (!externalMpv.playbackBitmapHud) {
      await externalMpv.showText('$announce $label', durationMs: 1600);
    }
    final ok = await externalMpv.loadFile(uri, title: label);
    if (!ok) {
      debugPrint('sdtv: zap loadfile failed for ${ch.name}');
      if (fallback != null) {
        await externalMpv.loadFile(fallback, title: label);
      } else {
        await externalMpv.showPlaybackError(channelName: label);
        return false;
      }
    }

    return externalMpv.ensureHealthyOrShowError(fallback, title: label);
  }

  /// Volume ± (D-pad / arrows). Steps of 5 on mpv's 0–100 scale + OSD.
  Future<void> watchVolumeDelta(int delta) async {
    if (!isWatchingExternal) return;
    if (watchMenuOpen) return;
    final now = DateTime.now();
    if (_lastVolAt != null &&
        now.difference(_lastVolAt!) < const Duration(milliseconds: 80)) {
      return;
    }
    _lastVolAt = now;
    await externalMpv.addVolume(delta);
  }

  Future<void> watchCycleMute() async {
    if (!isWatchingExternal) return;
    if (watchMenuOpen) {
      await externalMpv.cycleMute();
      await _paintWatchMenu();
      return;
    }
    await externalMpv.cycleMute();
  }

  /// Guide search (live + movies + TV shows). EPG can append later via same hits.
  GuideSearchIndex? _searchIndex;
  List<Object> _searchIndexOf = const [];

  /// Search index for the current catalogs. Catalog lists are replaced,
  /// never edited in place, so list identity tells when to rebuild.
  GuideSearchIndex _searchIndexNow() {
    final of = <Object>[
      categories,
      allChannels,
      vodCategories,
      allVod,
      seriesCategories,
      allSeries,
    ];
    final cached = _searchIndex;
    if (cached != null &&
        of.length == _searchIndexOf.length &&
        [
          for (var i = 0; i < of.length; i++)
            identical(of[i], _searchIndexOf[i]),
        ].every((same) => same)) {
      return cached;
    }
    _searchIndexOf = of;
    return _searchIndex = GuideSearchIndex(
      categories: [
        for (final c in categories) (id: c.categoryId, name: c.categoryName),
      ],
      channels: allChannels,
      vodCategories: [
        for (final c in vodCategories) (id: c.categoryId, name: c.categoryName),
      ],
      vodItems: allVod,
      seriesCategories: [
        for (final c in seriesCategories)
          (id: c.categoryId, name: c.categoryName),
      ],
      seriesItems: allSeries,
    );
  }

  /// Build the search index ahead of the first keystroke.
  void warmSearchIndex() => _searchIndexNow();

  List<GuideSearchHit> searchGuide(String query, {int maxResults = 120}) {
    if (query.trim().isEmpty) return const [];
    return _searchIndexNow().search(
      query,
      hiddenCategoryIds: _hiddenCategoryIds,
      favoriteKeys: _favoriteKeys.toSet(),
      maxResults: maxResults,
    );
  }

  // —— Short EPG (now / next mini guide) ——

  void _clearShortEpgCache() {
    _shortEpgCache.clear();
    _fullEpgCache.clear();
    _fullEpgInflight.clear();
    _miniGuideGen++;
    _epgGen++;
    unawaited(_epgDisk.close());
  }

  /// Show the saved guide for this provider before any request goes out.
  /// Real Xtream panels only: demo and M3U have nothing worth keeping.
  Future<void> _loadSavedGuide() async {
    if (!isLiveProvider) return;
    final gen = _epgGen;
    final saved = await _epgDisk.load(prefsScope);
    if (gen != _epgGen) return;
    for (final e in saved.entries) {
      _fullEpgCache.putIfAbsent(e.key, () => e.value);
    }
    debugPrint('sdtv: guide from disk: ${saved.length} channels');
    unawaited(_epgDisk.sweep());
  }

  /// Write pending guide changes to disk now (before quitting).
  Future<void> saveGuide() => _epgDisk.flush();

  /// True when [hit] should be fetched again (it is still shown meanwhile).
  static bool epgNeedsRefresh(ShortEpg? hit, DateTime now) {
    if (hit == null) return true;
    final fetched = hit.fetchedAt;
    if (fetched == null) return false;
    final age = now.difference(fetched);
    if (hit.isEmpty) return age >= _epgEmptyRetryAfter;
    if (age >= _epgRefreshAfter) return true;
    var lastEnd = hit.listings.first.end;
    for (final p in hit.listings) {
      if (p.end.isAfter(lastEnd)) lastEnd = p.end;
    }
    return lastEnd.isBefore(now.add(_epgRefreshWhenEndsWithin));
  }

  bool _epgFresh(ShortEpg hit, Duration ttl) {
    final fetched = hit.fetchedAt;
    if (fetched == null) return true;
    return DateTime.now().difference(fetched) <= ttl;
  }

  /// Cached short EPG if still fresh (no network).
  ShortEpg? cachedShortEpg(LiveChannel channel) {
    if (channel.streamId == 0 && !mockCatalog && !useDemo) return null;
    final full = _fullEpgCache[channel.streamId];
    if (full != null && !full.isEmpty) return full;
    final hit = _shortEpgCache[channel.streamId];
    if (hit == null) return null;
    if (!_epgFresh(hit, _shortEpgTtl)) return null;
    return hit;
  }

  /// Cached full TV Guide listings (from this session or disk), any age.
  ShortEpg? cachedFullEpg(LiveChannel channel) {
    if (channel.streamId == 0 && !mockCatalog && !useDemo) return null;
    return _fullEpgCache[channel.streamId];
  }

  /// One-line "now" under a channel name (null if unknown / M3U without EPG).
  String? shortEpgSubtitle(LiveChannel channel) {
    final epg = cachedShortEpg(channel);
    return epg?.guideSubtitle();
  }

  /// Fetch short EPG for [channel] (Xtream / demo). M3U returns empty.
  ///
  /// Uses a short in-memory TTL cache. Safe to call often (focus changes).
  Future<ShortEpg?> fetchShortEpg(
    LiveChannel channel, {
    bool force = false,
  }) async {
    if (useM3u) return null;
    final id = channel.streamId;
    // Demo/mock always has synthetic EPG even for odd ids.
    if (id == 0 && !mockCatalog && !useDemo) return null;

    if (!force) {
      final cached = cachedShortEpg(channel);
      if (cached != null) return cached;
      if (_epgBackingOff(id)) return null;
    }

    final client = _client;
    if (client == null) return null;

    try {
      final epg = await client.getShortEpg(id == 0 ? 1 : id, limit: 4);
      // Key by real stream id when non-zero so cache maps to the channel.
      final stored = ShortEpg(
        streamId: id == 0 ? epg.streamId : id,
        listings: epg.listings,
        fetchedAt: epg.fetchedAt ?? DateTime.now(),
      );
      if (id != 0) {
        _shortEpgCache[id] = stored;
      } else if (mockCatalog || useDemo) {
        _shortEpgCache[stored.streamId] = stored;
      }
      notifyListeners();
      return stored;
    } catch (e) {
      debugPrint('sdtv: short EPG failed for ${channel.name}: $e');
      _noteEpgFailure(id, e);
      return null;
    }
  }

  /// Prefetch now/next for a few channels (guide focus neighborhood).
  void prefetchShortEpgAround(List<LiveChannel> channels, int focusIndex) {
    if (useM3u || _client == null) return;
    if (channels.isEmpty) return;
    final start = (focusIndex - 2).clamp(0, channels.length - 1);
    final end = (focusIndex + 4).clamp(0, channels.length - 1);
    for (var i = start; i <= end; i++) {
      final ch = channels[i];
      if (cachedShortEpg(ch) != null) continue;
      unawaited(fetchShortEpg(ch));
    }
  }

  /// Fetch a longer EPG table for the TV Guide grid.
  ///
  /// Tries Xtream `get_simple_data_table`, then `get_short_epg`. M3U is empty.
  Future<ShortEpg?> fetchFullEpg(
    LiveChannel channel, {
    bool force = false,
  }) async {
    if (useM3u) return null;
    final id = channel.streamId;
    if (id == 0 && !mockCatalog && !useDemo) return null;

    final cached = cachedFullEpg(channel);
    if (!force) {
      if (!epgNeedsRefresh(cached, DateTime.now())) return cached;
      if (_epgBackingOff(id)) return cached;
    }
    final inflight = _fullEpgInflight[id];
    if (inflight != null) return inflight;
    final fut = _fetchFullEpgNow(channel);
    _fullEpgInflight[id] = fut;
    try {
      return await fut;
    } finally {
      if (identical(_fullEpgInflight[id], fut)) _fullEpgInflight.remove(id);
    }
  }

  Future<ShortEpg?> _fetchFullEpgNow(LiveChannel channel) async {
    final id = channel.streamId;
    final gen = _epgGen;
    final client = _client;
    if (client == null) return null;

    final sid = id == 0 ? 1 : id;
    ShortEpg? stored;
    try {
      var epg = await client.getSimpleEpg(sid);
      if (epg.isEmpty) {
        epg = await client.getShortEpg(sid, limit: 12);
      }
      stored = ShortEpg(
        streamId: id == 0 ? epg.streamId : id,
        listings: epg.listings,
        fetchedAt: epg.fetchedAt ?? DateTime.now(),
      );
    } catch (e) {
      debugPrint('sdtv: simple EPG failed for ${channel.name}: $e');
      // A busy panel won't answer the second endpoint either.
      if (e is XtreamException && e.statusCode == 503) {
        _noteEpgFailure(id, e);
        return cachedFullEpg(channel);
      }
      try {
        final epg = await client.getShortEpg(sid, limit: 12);
        stored = ShortEpg(
          streamId: id == 0 ? epg.streamId : id,
          listings: epg.listings,
          fetchedAt: epg.fetchedAt ?? DateTime.now(),
        );
      } catch (e2) {
        debugPrint('sdtv: short EPG fallback failed for ${channel.name}: $e2');
        _noteEpgFailure(id, e2);
        // Keep showing what we had; a failed refresh is not "no guide".
        return cachedFullEpg(channel);
      }
    }

    if (gen != _epgGen) return null; // source switched meanwhile
    if (id != 0) {
      if (isLiveProvider) {
        stored = EpgDiskCache.trim(stored, DateTime.now());
        _epgDisk.put(stored);
      }
      _fullEpgCache[id] = stored;
      _shortEpgCache[id] = stored;
    } else if (mockCatalog || useDemo) {
      _fullEpgCache[stored.streamId] = stored;
      _shortEpgCache[stored.streamId] = stored;
    }
    notifyListeners();
    return stored;
  }

  /// Prefetch full EPG for the TV Guide neighborhood (heavier than now/next).
  void prefetchFullEpgAround(List<LiveChannel> channels, int focusIndex) {
    if (useM3u || _client == null) return;
    if (channels.isEmpty) return;
    final start = (focusIndex - 3).clamp(0, channels.length - 1);
    final end = (focusIndex + 8).clamp(0, channels.length - 1);
    final now = DateTime.now();
    for (var i = start; i <= end; i++) {
      final ch = channels[i];
      if (!epgNeedsRefresh(cachedFullEpg(ch), now)) continue;
      unawaited(fetchFullEpg(ch));
    }
  }

  /// Most background guide fetches per launch.
  static const _epgWarmCap = 200;

  /// Refresh the guide the viewer is likely to look at, a little at a time:
  /// ★ Favorites, then the last-watched channel's category, then the rest of
  /// the category the guide opened on. Other categories load when opened.
  Future<void> _warmGuide() async {
    if (!isLiveProvider) return;
    final gen = _epgGen;
    final order = <LiveChannel>[];
    final seen = <int>{};
    void addAll(Iterable<LiveChannel> chans) {
      for (final c in chans) {
        if (c.streamId != 0 && seen.add(c.streamId)) order.add(c);
      }
    }

    addAll(favoriteChannels);
    final lastCat = lastPlayedChannel?.categoryId;
    if (lastCat != null && lastCat.isNotEmpty) {
      addAll(allChannels.where((c) => c.categoryId == lastCat));
    }
    addAll(channelsInCategory);

    var fetched = 0;
    for (final ch in order) {
      if (gen != _epgGen || fetched >= _epgWarmCap) return;
      if (!epgNeedsRefresh(cachedFullEpg(ch), DateTime.now())) continue;
      // Leave the panel alone while video plays or after it said it is busy.
      while (gen == _epgGen &&
          (isWatchingExternal ||
              (_epgPanelBusyUntil?.isAfter(DateTime.now()) ?? false))) {
        await Future<void>.delayed(const Duration(seconds: 5));
      }
      if (gen != _epgGen) return;
      await fetchFullEpg(ch);
      fetched++;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    if (fetched > 0) debugPrint('sdtv: guide warm fetched $fetched channels');
  }

  /// TiviMate-style mini guide OSD on mpv (channel + now + next).
  ///
  /// [channelLineFirst] flashes the channel name while the EPG request is in
  /// flight (skip when the zap path already showed the name).
  Future<void> showMiniGuide({
    LiveChannel? channel,
    String? prefix,
    int durationMs = 5000,
    bool channelLineFirst = true,
  }) async {
    final ch = channel ?? nowPlaying;
    if (ch == null || !isWatchingExternal) return;
    if (watchMenuOpen) return;
    // The Flutter bitmap already shows the title. Skip the text banner so it
    // does not show through the transparent middle of the HUD.
    if (externalMpv.playbackBitmapHud) return;

    final gen = ++_miniGuideGen;
    final label = ch.num > 0 ? '${ch.num}. ${ch.name}' : ch.name;

    final heading = prefix != null ? '$prefix $label' : label;
    if (channelLineFirst) {
      await externalMpv.showLiveBanner(title: heading, durationMs: 1400);
    }

    final epg = await fetchShortEpg(ch);
    if (gen != _miniGuideGen) return; // newer zap won
    if (!isWatchingExternal || watchMenuOpen) return;
    if (nowPlaying?.favoriteKey != ch.favoriteKey) return;

    if (epg == null || epg.isEmpty) {
      // M3U has no Xtream short EPG — keep the simple channel banner only.
      // Never flash "No EPG" as a scary error (looked like pause/menu broke).
      if (!channelLineFirst) {
        await externalMpv.showLiveBanner(title: heading, durationMs: 2200);
      }
      return;
    }

    final when = DateTime.now();
    final now = epg.nowAt(when);
    final next = epg.nextAt(when);
    String? nowLine;
    String? nextLine;
    String clip(String s) {
      final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
      return t.length <= 48 ? t : '${t.substring(0, 47)}…';
    }

    if (now != null) {
      nowLine = 'NOW  ${now.timeRangeLabel()}  ${clip(now.title)}';
    }
    if (next != null) {
      nextLine = 'NEXT ${next.startTimeLabel()}  ${clip(next.title)}';
    }
    await externalMpv.showLiveBanner(
      title: heading,
      nowLine: nowLine,
      nextLine: nextLine,
      durationMs: durationMs,
    );
  }

  /// After stream is up: wait for IPC + first health pass, then mini guide.
  Future<void> _showMiniGuideWhenReady(LiveChannel channel) async {
    for (var i = 0; i < 25; i++) {
      if (!isWatchingExternal) return;
      if (externalMpv.isRunning) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // After hint + health grace. Don't pile EPG HTTP on the panel at the
    // same moment as the 2s stream health check (one-line accounts blip).
    await Future<void>.delayed(const Duration(milliseconds: 3200));
    if (!isWatchingExternal || watchMenuOpen) return;
    if (nowPlaying?.favoriteKey != channel.favoriteKey) return;
    await showMiniGuide(channel: channel, channelLineFirst: true);
  }

  /// Resolve a stored favorite key to a live catalog channel (best-effort).
  LiveChannel? channelForFavoriteKey(String key) {
    for (final c in allChannels) {
      if (c.favoriteKey == key) return c;
    }
    // Legacy keys / collisions: try stream id or name prefix.
    if (key.startsWith('i:')) {
      final id = int.tryParse(key.substring(2));
      if (id != null && id != 0) {
        for (final c in allChannels) {
          if (c.streamId == id) return c;
        }
      }
    }
    if (key.startsWith('n:')) {
      final rest = key.substring(2);
      final pipe = rest.lastIndexOf('|');
      final name = pipe >= 0 ? rest.substring(0, pipe) : rest;
      final cat = pipe >= 0 ? rest.substring(pipe + 1) : null;
      for (final c in allChannels) {
        if (c.name.trim().toLowerCase() != name) continue;
        if (cat == null || cat.isEmpty || c.categoryId == cat) return c;
      }
    }
    return null;
  }

  /// Jump guide selection to a category (and optional channel).
  void focusGuideTarget({required String categoryId, LiveChannel? channel}) {
    if (categoryId == kFavoritesCategoryId ||
        categories.any((c) => c.categoryId == categoryId)) {
      selectedCategoryId = categoryId;
    }
    notifyListeners();
  }

  /// Starred live channels in star order.
  List<LiveChannel> get favoriteChannels {
    // Preserve star order from prefs; resolve keys robustly (not map-by-key
    // only — duplicate favoriteKey used to drop channels silently).
    final out = <LiveChannel>[];
    final seen = <String>{};
    for (final k in _favoriteKeys) {
      final ch = channelForFavoriteKey(k);
      if (ch == null) continue;
      if (!seen.add(ch.favoriteKey)) continue;
      out.add(ch);
    }
    return out;
  }

  List<LiveChannel> get channelsInCategory {
    final id = selectedCategoryId;
    if (id == kFavoritesCategoryId) return favoriteChannels;
    if (id == null) return allChannels;
    return allChannels.where((c) => c.categoryId == id).toList();
  }

  /// Boot: restore saved session or land on login.
  Future<void> bootstrap() async {
    phase = SessionPhase.boot;
    errorMessage = null;
    notifyListeners();

    useDemo = _settings.useDemo;
    useM3u = _settings.useM3u;
    if (_settings.hasSavedSession) {
      try {
        if (useDemo) {
          await connectDemo(save: false);
        } else if (useM3u && _settings.m3uUrl != null) {
          await connectM3u(_settings.m3uUrl!, save: false);
        } else {
          final creds = _settings.credentials;
          if (creds != null) {
            await connectRemote(creds, save: false);
          } else {
            phase = SessionPhase.login;
            notifyListeners();
          }
        }
        return;
      } catch (e) {
        errorMessage = e.toString();
        phase = SessionPhase.login;
        notifyListeners();
        return;
      }
    }

    phase = SessionPhase.login;
    notifyListeners();
  }

  Future<void> connectDemo({bool save = true}) async {
    phase = SessionPhase.loading;
    errorMessage = null;
    notifyListeners();

    try {
      final client = await loadMockXtreamClient();
      useM3u = false;
      m3uPlaylistUrl = null;
      await _finishConnect(
        client,
        useDemo: true,
        mockCatalog: true,
        save: save,
      );
      if (save) {
        await _rememberSavedSource(SavedSource.demo());
      }
    } catch (e) {
      errorMessage = 'Demo load failed: $e';
      phase = SessionPhase.login;
      notifyListeners();
    }
  }

  /// Load a remote M3U / M3U8 **playlist** URL (user-supplied, legal lists only).
  Future<void> connectM3u(String playlistUrl, {bool save = true}) async {
    phase = SessionPhase.loading;
    errorMessage = null;
    notifyListeners();

    final loader = M3uLoader();
    try {
      final pl = await loader.load(playlistUrl);
      try {
        if (_client is HttpXtreamClient) {
          (_client as HttpXtreamClient).close();
        }
      } catch (_) {}
      _client = null;
      useDemo = false;
      mockCatalog = false;
      useM3u = true;
      m3uPlaylistUrl = playlistUrl.trim();
      _clearShortEpgCache();
      userInfo = UserInfo(username: 'm3u', status: 'Active');
      categories = pl.categories;
      allChannels = pl.channels;
      // Scope depends on m3uPlaylistUrl — already set above.
      if (save) {
        await _settings.saveSession(
          useDemo: false,
          useM3u: true,
          m3uUrl: m3uPlaylistUrl,
        );
      }
      _reloadGuidePrefs();
      applyGuideLanding();
      if (save) {
        await _rememberSavedSource(SavedSource.m3u(url: m3uPlaylistUrl!));
      }
      phase = SessionPhase.browse;
      vodCatalogReady = true;
      vodError = 'Movies need an Xtream panel (not M3U).';
      notifyListeners();
    } on XtreamException catch (e) {
      errorMessage = e.message;
      phase = SessionPhase.login;
      notifyListeners();
    } catch (e) {
      errorMessage = e.toString();
      phase = SessionPhase.login;
      notifyListeners();
    } finally {
      loader.close();
    }
  }

  /// Failures against a real panel — used to enforce cooldown (avoid bans).
  int _liveFailCount = 0;
  DateTime? _liveCooldownUntil;

  /// Remaining live-connect cooldown, if any.
  Duration? get liveConnectCooldownRemaining {
    final until = _liveCooldownUntil;
    if (until == null) return null;
    final left = until.difference(DateTime.now());
    if (left.isNegative) return null;
    return left;
  }

  /// Connect to a provider (or mock if [SDTV_FORCE_MOCK]=1).
  Future<void> connectRemote(
    XtreamCredentials credentials, {
    bool save = true,
  }) async {
    phase = SessionPhase.loading;
    errorMessage = null;
    notifyListeners();

    try {
      if (!XtreamCredentials.isPlausibleServerUrl(credentials.baseUrl)) {
        throw XtreamException(
          'Server URL must look like http://host:port (not a placeholder).',
        );
      }

      // Product default: Connect = real Xtream.
      // CI / safe offline: SDTV_FORCE_MOCK=1 (or legacy SDTV_ALLOW_LIVE=0).
      final forceMock =
          _envFlag('SDTV_FORCE_MOCK') || _envIsFalse('SDTV_ALLOW_LIVE');

      if (!forceMock) {
        final left = liveConnectCooldownRemaining;
        if (left != null) {
          final secs = left.inSeconds.clamp(1, 3600);
          throw XtreamException(
            'Live connect cooling down (${secs}s). '
            'Wait before trying again — repeated failures can flag or ban accounts. '
            'Use Demo playlist meanwhile.',
          );
        }
      }

      final XtreamClient client;
      final bool mock;
      if (forceMock) {
        client = await loadMockXtreamClient(credentials: credentials);
        mock = true;
      } else {
        client = HttpXtreamClient(credentials: credentials);
        mock = false;
      }
      useM3u = false;
      m3uPlaylistUrl = null;
      await _finishConnect(
        client,
        useDemo: false,
        mockCatalog: mock,
        save: save,
        credentials: credentials,
      );
      // Success — reset fail budget.
      _liveFailCount = 0;
      _liveCooldownUntil = null;
    } on XtreamException catch (e) {
      errorMessage = _noteLiveConnectFailure(e);
      phase = SessionPhase.login;
      notifyListeners();
    } catch (e) {
      errorMessage = _noteLiveConnectFailure(XtreamException(e.toString()));
      phase = SessionPhase.login;
      notifyListeners();
    }
  }

  /// Record failure, set cooldown, return user-facing message.
  String _noteLiveConnectFailure(XtreamException e) {
    if (e.message.contains('cooling down')) {
      return e.message;
    }
    // Only throttle real-panel attempts (not mock).
    if (_envFlag('SDTV_FORCE_MOCK') || _envIsFalse('SDTV_ALLOW_LIVE')) {
      return e.message;
    }
    _liveFailCount++;
    // 15s → 45s → 2m → 5m — avoid hammering panels / CF.
    final seconds = switch (_liveFailCount) {
      1 => 15,
      2 => 45,
      3 => 120,
      _ => 300,
    };
    _liveCooldownUntil = DateTime.now().add(Duration(seconds: seconds));
    final hint = e.statusCode == 403
        ? ' HTTP 403 can mean IP/Cloudflare block — stop retrying; check TiviMate and provider support.'
        : '';
    return '${e.message}$hint Wait ${seconds}s before Connect again (or use Demo).';
  }

  Future<void> _finishConnect(
    XtreamClient client, {
    required bool useDemo,
    required bool mockCatalog,
    required bool save,
    XtreamCredentials? credentials,
  }) async {
    final info = await client.authenticate();
    final cats = await client.getLiveCategories();
    final streams = await client.getLiveStreams();

    if (cats.isEmpty && streams.isEmpty) {
      throw XtreamException('Login OK but no live categories or channels.');
    }

    // Close previous HTTP client if any.
    try {
      if (_client is HttpXtreamClient) {
        (_client as HttpXtreamClient).close();
      }
    } catch (_) {}

    _client = client;
    userInfo = info;
    categories = cats;
    allChannels = streams;
    this.useDemo = useDemo;
    this.mockCatalog = mockCatalog;
    _clearShortEpgCache();
    // Save credentials first so [prefsScope] matches while loading last-played.
    if (save) {
      await _settings.saveSession(
        useDemo: useDemo,
        useM3u: false,
        credentials: credentials,
      );
    }
    _reloadGuidePrefs();
    applyGuideLanding();
    await _loadSavedGuide();

    if (save && credentials != null && !useDemo && !mockCatalog) {
      await _rememberSavedSource(SavedSource.xtream(credentials: credentials));
    }

    phase = SessionPhase.browse;
    notifyListeners();
    unawaited(_warmGuide());
    unawaited(loadVodCatalog());
    unawaited(loadSeriesCatalog());
    unawaited(refreshHomeLists());
  }

  /// Fallback when no last-played: ★ Favorites if starred, else first visible.
  String? _defaultCategoryId(List<MediaCategory> cats) {
    if (_favoriteKeys.isNotEmpty) return kFavoritesCategoryId;
    for (final c in cats) {
      if (!_hiddenCategoryIds.contains(c.categoryId)) {
        return c.categoryId;
      }
    }
    return kFavoritesCategoryId;
  }

  /// Cold start: last LIVE/MOVIES/TV SHOWS tab. Live opens on the category
  /// of the last channel played (the guide then focuses that channel), else
  /// ★ Favorites or the first visible category. Movies restores the last
  /// VOD category you were browsing.
  void applyGuideLanding() {
    final m = _settings.guideLanding(prefsScope);
    final section = m['section'];
    if (section == 'movies' && !useM3u) {
      guideSection = GuideSection.movies;
    } else if (section == 'series' && !useM3u) {
      guideSection = GuideSection.series;
    } else {
      guideSection = GuideSection.live;
    }
    selectedCategoryId = _defaultCategoryId(categories);
    if (guideSection == GuideSection.live) {
      final fallback = selectedCategoryId;
      if (!applyLastPlayedSelection() ||
          !browseCategories.any((c) => c.categoryId == selectedCategoryId)) {
        // Gone, hidden, or not a guide category any more.
        selectedCategoryId = fallback;
      }
    }
    _applySavedVodCategory(m['vodCategoryId']);
    _applySavedSeriesCategory(m['seriesCategoryId']);
    debugPrint(
      'sdtv: guide landing section=${guideSection.name} '
      'liveCat=$selectedCategoryId vodCat=$selectedVodCategoryId '
      'seriesCat=$selectedSeriesCategoryId',
    );
  }

  void _applySavedVodCategory(String? vodId) {
    if (vodId == kFavoritesCategoryId) {
      selectedVodCategoryId = kFavoritesCategoryId;
      return;
    }
    if (vodId == null || vodId.isEmpty || vodCategories.isEmpty) {
      if (selectedVodCategoryId == null && vodCategories.isNotEmpty) {
        selectedVodCategoryId = vodCategories.first.categoryId;
      }
      return;
    }
    final ok = vodCategories.any(
      (c) =>
          c.categoryId == vodId &&
          !isCategoryHiddenIn(GuideSection.movies, vodId),
    );
    selectedVodCategoryId = ok ? vodId : vodCategories.first.categoryId;
  }

  void _applySavedSeriesCategory(String? seriesId) {
    if (seriesId == kFavoritesCategoryId) {
      selectedSeriesCategoryId = kFavoritesCategoryId;
      return;
    }
    if (seriesId == null || seriesId.isEmpty || seriesCategories.isEmpty) {
      if (selectedSeriesCategoryId == null && seriesCategories.isNotEmpty) {
        selectedSeriesCategoryId = seriesCategories.first.categoryId;
      }
      return;
    }
    final ok = seriesCategories.any(
      (c) =>
          c.categoryId == seriesId &&
          !isCategoryHiddenIn(GuideSection.series, seriesId),
    );
    selectedSeriesCategoryId = ok
        ? seriesId
        : seriesCategories.first.categoryId;
  }

  Future<void> rememberGuideLanding() async {
    try {
      final section = switch (guideSection) {
        GuideSection.movies => 'movies',
        GuideSection.series => 'series',
        GuideSection.live => 'live',
      };
      await _settings.setGuideLanding(
        prefsScope,
        section: section,
        vodCategoryId: selectedVodCategoryId,
        seriesCategoryId: selectedSeriesCategoryId,
      );
    } catch (e) {
      debugPrint('sdtv: rememberGuideLanding failed: $e');
    }
  }

  void selectCategory(String categoryId) {
    selectedCategoryId = categoryId;
    notifyListeners();
  }

  void selectVodCategory(String categoryId) {
    selectedVodCategoryId = categoryId;
    notifyListeners();
    unawaited(rememberGuideLanding());
  }

  void selectSeriesCategory(String categoryId) {
    selectedSeriesCategoryId = categoryId;
    notifyListeners();
    unawaited(rememberGuideLanding());
  }

  Future<void> setGuideSection(GuideSection section) async {
    if (guideSection == section) return;
    guideSection = section;
    notifyListeners();
    unawaited(rememberGuideLanding());
    if (section == GuideSection.movies && !vodCatalogReady) {
      await loadVodCatalog();
    }
    if (section == GuideSection.series && !seriesCatalogReady) {
      await loadSeriesCatalog();
    }
  }

  Future<void> loadVodCatalog() async {
    if (useM3u && !useDemo && !mockCatalog) {
      vodCategories = const [];
      allVod = const [];
      vodCatalogReady = true;
      vodError = 'Movies need an Xtream panel (not M3U).';
      notifyListeners();
      return;
    }
    final client = _client;
    if (client == null) {
      vodError = 'No catalog client.';
      notifyListeners();
      return;
    }
    vodError = null;
    notifyListeners();
    final scope = prefsScope;
    void apply(List<MediaCategory> cats, List<VodItem> items) {
      final first = !vodCatalogReady;
      vodCategories = cats;
      allVod = items;
      vodCatalogReady = true;
      if (first) {
        _applySavedVodCategory(_settings.guideLanding(scope)['vodCategoryId']);
      }
    }

    // Last run's lists first (Home and the grid fill in now), then the
    // panel's; those replace them only if something changed.
    var fromDisk = false;
    if (!vodCatalogReady) {
      final saved = await _catalogDisk.loadMovies(scope);
      if (saved != null && !vodCatalogReady && scope == prefsScope) {
        apply(saved.categories, saved.items);
        fromDisk = true;
        notifyListeners();
      }
    }
    try {
      final cats = await client.getVodCategories();
      final items = await client.getVodStreams();
      if (scope != prefsScope) return;
      final changed = await _catalogDisk.saveMovies(scope, cats, items);
      if (changed || !fromDisk) apply(cats, items);
      debugPrint(
        'sdtv: VOD catalog cats=${cats.length} items=${items.length}'
        '${fromDisk ? (changed ? ' (updated saved copy)' : ' (same as saved)') : ''}',
      );
    } catch (e) {
      if (!fromDisk) {
        vodError = e.toString();
        vodCatalogReady = true;
      }
      debugPrint('sdtv: VOD catalog failed: $e');
    }
    notifyListeners();
    unawaited(refreshBecauseRows());
  }

  Future<void> loadSeriesCatalog() async {
    if (useM3u && !useDemo && !mockCatalog) {
      seriesCategories = const [];
      allSeries = const [];
      seriesCatalogReady = true;
      seriesError = 'TV Shows need an Xtream panel (not M3U).';
      notifyListeners();
      return;
    }
    final client = _client;
    if (client == null) {
      seriesError = 'No catalog client.';
      notifyListeners();
      return;
    }
    seriesError = null;
    notifyListeners();
    final scope = prefsScope;
    void apply(List<MediaCategory> cats, List<SeriesItem> items) {
      final first = !seriesCatalogReady;
      seriesCategories = cats;
      allSeries = items;
      seriesCatalogReady = true;
      if (first) {
        _applySavedSeriesCategory(
          _settings.guideLanding(scope)['seriesCategoryId'],
        );
      }
    }

    var fromDisk = false;
    if (!seriesCatalogReady) {
      final saved = await _catalogDisk.loadShows(scope);
      if (saved != null && !seriesCatalogReady && scope == prefsScope) {
        apply(saved.categories, saved.items);
        fromDisk = true;
        notifyListeners();
      }
    }
    try {
      final cats = await client.getSeriesCategories();
      final items = await client.getSeries();
      if (scope != prefsScope) return;
      final changed = await _catalogDisk.saveShows(scope, cats, items);
      if (changed || !fromDisk) apply(cats, items);
      debugPrint(
        'sdtv: series catalog cats=${cats.length} items=${items.length}'
        '${fromDisk ? (changed ? ' (updated saved copy)' : ' (same as saved)') : ''}',
      );
    } catch (e) {
      if (!fromDisk) {
        seriesError = e.toString();
        seriesCatalogReady = true;
      }
      debugPrint('sdtv: series catalog failed: $e');
    }
    notifyListeners();
    unawaited(refreshBecauseRows());
  }

  Future<void> openSeriesDetail(SeriesItem item) async {
    seriesDetailItem = item;
    vodDetailItem = item.asVodItem;
    final cached = _seriesInfoCache[item.seriesId];
    seriesCatalog = cached;
    vodDetail = cached?.info ?? VodInfo.fromVodItem(item.asVodItem);
    vodDetailLoading = cached == null;
    detailRatings = null;
    detailRatingsNote = null;
    notifyListeners();
    final client = _client;
    if (client == null) {
      vodDetailLoading = false;
      notifyListeners();
      return;
    }
    try {
      final cat = await client.getSeriesInfo(item.seriesId);
      _seriesInfoCache[item.seriesId] = cat;
      if (seriesDetailItem?.seriesId != item.seriesId) return;
      seriesCatalog = cat;
      vodDetail = cat.info;
    } catch (e) {
      debugPrint('sdtv: getSeriesInfo failed: $e');
    }
    if (seriesDetailItem?.seriesId != item.seriesId) return;
    vodDetailLoading = false;
    notifyListeners();
    final info = vodDetail;
    if (info != null) {
      await _loadDetailRatings(
        info,
        series: true,
        isCurrent: () => seriesDetailItem?.seriesId == item.seriesId,
      );
    }
  }

  /// Episode list for [item], from cache or `get_series_info`.
  /// Does not open the title landing.
  Future<SeriesCatalog?> ensureSeriesInfo(SeriesItem item) async {
    final cached = _seriesInfoCache[item.seriesId];
    if (cached != null) return cached;
    final client = _client;
    if (client == null) return null;
    try {
      final cat = await client.getSeriesInfo(item.seriesId);
      _seriesInfoCache[item.seriesId] = cat;
      return cat;
    } catch (e) {
      debugPrint('sdtv: getSeriesInfo failed: $e');
      return null;
    }
  }

  Map<String, String> seriesResume(SeriesItem item) =>
      _settings.seriesResume(prefsScope, '${item.seriesId}');

  int episodeProgressSeconds(SeriesEpisode ep) =>
      _settings.vodProgressSeconds(prefsScope, ep.progressKey);

  int episodeProgressById(String episodeId) {
    if (episodeId.isEmpty) return 0;
    return _settings.vodProgressSeconds(prefsScope, 'se:$episodeId');
  }

  Future<String?> watchSeriesEpisode(
    SeriesItem show,
    SeriesEpisode episode, {
    bool fromBeginning = false,
  }) async {
    if (_watchInFlight || externalMpv.isRunning) {
      debugPrint('sdtv: watchSeriesEpisode ignored (already watching)');
      return null;
    }
    watchingVod = true;
    nowPlayingVod = null;
    nowPlaying = null;
    nowPlayingSeries = show;
    nowPlayingEpisode = episode;
    // Watching a show marked watched again: it's back in Continue watching.
    unawaited(setTitleWatched(show.favoriteKey, false));
    _watchInFlight = true;
    _seriesAdvanceInFlight = false;
    _seriesEndHintShown = false;
    _lastSeriesAdvanceAt = null;
    notifyListeners();

    final uri = resolveSeriesPlayUri(episode);
    if (uri == null) {
      _watchInFlight = false;
      watchingVod = false;
      nowPlayingEpisode = null;
      nowPlayingSeries = null;
      return 'No playable URL for this episode.';
    }

    final saved = episodeProgressSeconds(episode);
    final startAt = (!fromBeginning && saved > 15)
        ? Duration(seconds: saved)
        : null;
    _startStallWatch();
    _startVodProgressWatch();
    try {
      final result = await externalMpv.playFullscreen(
        uri,
        fallbackTitle: '${show.name} S${episode.season}E${episode.episodeNum}',
        vod: true,
        startAt: startAt,
      );
      await _saveVodProgress();
      if (result.busy) return null;
      if (!result.started) return result.error ?? 'mpv failed to start';
      return null;
    } finally {
      _stopVodProgressWatch();
      _stopStallWatch();
      _watchInFlight = false;
      watchingVod = false;
      nowPlayingEpisode = null;
      nowPlayingSeries = null;
      _seriesAdvanceInFlight = false;
      _seriesEndHintShown = false;
      _lastSeriesAdvanceAt = null;
      watchMenuOpen = false;
      watchStallOpen = false;
      notifyListeners();
    }
  }

  Uri? resolveSeriesPlayUri(SeriesEpisode episode) {
    if (useDemo || mockCatalog) return Uri.parse(kDemoPlaybackUri);
    return _client?.seriesPlayUrl(episode);
  }

  /// True when this poll handled series EOF (next episode, or last-episode hold).
  /// The episode after the one playing, if the show has one.
  SeriesEpisode? get nextEpisode {
    final current = nowPlayingEpisode;
    if (!watchingVod || current == null || nowPlayingSeries == null) {
      return null;
    }
    return seriesCatalog?.nextEpisode(current);
  }

  /// HUD Next ep: save this episode's position, then play the next one in
  /// the same mpv (same path as the automatic advance at the end).
  Future<void> watchNextEpisode() async {
    final show = nowPlayingSeries;
    final next = nextEpisode;
    if (!isWatchingExternal || show == null || next == null) return;
    if (_seriesAdvanceInFlight || watchMenuOpen) return;
    _seriesAdvanceInFlight = true;
    try {
      await _saveVodProgress();
      await _advanceToSeriesEpisode(show, next);
    } finally {
      _seriesAdvanceInFlight = false;
      notifyListeners();
    }
  }

  Future<bool> _tryAdvanceSeriesEpisode() async {
    if (!watchingVod || nowPlayingEpisode == null) return false;
    if (watchMenuOpen || watchStallOpen || _seriesAdvanceInFlight) {
      return false;
    }
    final lastAt = _lastSeriesAdvanceAt;
    if (lastAt != null &&
        DateTime.now().difference(lastAt) < const Duration(seconds: 4)) {
      return true;
    }

    final eof = await externalMpv.getProperty('eof-reached');
    var atEnd = eof == true || eof == 'yes';
    if (!atEnd) {
      try {
        final pos = await externalMpv.timePos();
        final dur = await externalMpv.duration();
        atEnd =
            dur.inSeconds > 15 &&
            pos.inSeconds >= dur.inSeconds - 2 &&
            pos.inSeconds > kVodResumeMinSeconds;
      } catch (_) {
        atEnd = false;
      }
    }
    if (!atEnd) return false;
    if (_seriesAdvanceInFlight || watchMenuOpen || !watchingVod) return true;

    final show = nowPlayingSeries;
    final current = nowPlayingEpisode;
    if (show == null || current == null) return true;
    final next = seriesCatalog?.nextEpisode(current);
    if (next == null) {
      if (!_seriesEndHintShown) {
        await _saveVodProgress();
        _seriesEndHintShown = true;
        await externalMpv.showText(
          '${show.name}\nLast episode · B back',
          durationMs: 2800,
        );
      }
      return true;
    }

    _seriesAdvanceInFlight = true;
    try {
      await _saveVodProgress();
      await _advanceToSeriesEpisode(show, next);
    } finally {
      _seriesAdvanceInFlight = false;
    }
    return true;
  }

  Future<void> _advanceToSeriesEpisode(
    SeriesItem show,
    SeriesEpisode next,
  ) async {
    _lastSeriesAdvanceAt = DateTime.now();
    try {
      final uri = resolveSeriesPlayUri(next);
      if (uri == null) {
        await externalMpv.showText(
          'No URL for S${next.season}E${next.episodeNum}',
          durationMs: 2800,
        );
        return;
      }

      nowPlayingEpisode = next;
      final title = '${show.name}  S${next.season}E${next.episodeNum}';
      final ok = await externalMpv.loadFile(uri, title: title);
      if (!ok) {
        await externalMpv.showText(
          'Could not start S${next.season}E${next.episodeNum}',
          durationMs: 2800,
        );
        return;
      }
      await externalMpv.setPaused(false);

      final saved = episodeProgressSeconds(next);
      if (saved > kVodResumeMinSeconds && !isEpisodeWatched(next)) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        await externalMpv.seekTo(Duration(seconds: saved));
      }

      await _settings.setSeriesResume(
        prefsScope,
        seriesId: '${show.seriesId}',
        episodeId: next.id,
        season: next.season,
        episodeNum: next.episodeNum,
      );
      _stallSince = null;
      _lastStallPos = null;
      _sawPlaybackClock = false;
      _seriesEndHintShown = false;

      final epTitle = next.title.trim();
      final line = epTitle.isEmpty
          ? 'S${next.season}E${next.episodeNum}'
          : 'S${next.season}E${next.episodeNum}  $epTitle';
      await externalMpv.showText('${show.name}\n$line', durationMs: 2800);
    } finally {
      _lastSeriesAdvanceAt = DateTime.now();
    }
  }

  Uri? resolveVodPlayUri(VodItem item) {
    if (useDemo || mockCatalog) return Uri.parse(kDemoPlaybackUri);
    return _client?.vodPlayUrl(item);
  }

  Future<void> openVodDetail(VodItem item) async {
    seriesDetailItem = null;
    seriesCatalog = null;
    vodDetailItem = item;
    vodDetail = _vodInfoCache[item.streamId] ?? VodInfo.fromVodItem(item);
    vodDetailLoading = !_vodInfoCache.containsKey(item.streamId);
    detailRatings = null;
    detailRatingsNote = null;
    notifyListeners();
    final client = _client;
    if (client == null) {
      vodDetailLoading = false;
      notifyListeners();
      return;
    }
    try {
      final info = await client.getVodInfo(item.streamId);
      _vodInfoCache[item.streamId] = info;
      if (vodDetailItem?.streamId != item.streamId) return;
      vodDetail = info;
    } catch (e) {
      debugPrint('sdtv: getVodInfo failed: $e');
    }
    if (vodDetailItem?.streamId != item.streamId) return;
    vodDetailLoading = false;
    notifyListeners();
    final info = vodDetail;
    if (info != null) {
      await _loadDetailRatings(
        info,
        series: false,
        isCurrent: () =>
            seriesDetailItem == null &&
            vodDetailItem?.streamId == item.streamId,
      );
    }
  }

  void closeVodDetail() {
    vodDetailItem = null;
    vodDetail = null;
    vodDetailLoading = false;
    seriesDetailItem = null;
    seriesCatalog = null;
    notifyListeners();
  }

  Future<String?> watchVod(VodItem item, {bool fromBeginning = false}) async {
    if (_watchInFlight || externalMpv.isRunning) {
      debugPrint('sdtv: watchVod ignored (already watching)');
      return null;
    }
    watchingVod = true;
    nowPlayingVod = item;
    nowPlaying = null;
    _watchInFlight = true;
    notifyListeners();

    final uri = resolveVodPlayUri(item);
    if (uri == null) {
      _watchInFlight = false;
      watchingVod = false;
      return 'No playable URL for this title.';
    }

    final saved = _settings.vodProgressSeconds(prefsScope, item.favoriteKey);
    final startAt = (!fromBeginning && saved > 15)
        ? Duration(seconds: saved)
        : null;
    _startStallWatch();
    _startVodProgressWatch();
    try {
      final result = await externalMpv.playFullscreen(
        uri,
        fallbackTitle: item.name,
        vod: true,
        startAt: startAt,
      );
      await _saveVodProgress();
      if (result.busy) return null;
      if (!result.started) return result.error ?? 'mpv failed to start';
      return null;
    } finally {
      _stopVodProgressWatch();
      _stopStallWatch();
      _watchInFlight = false;
      watchingVod = false;
      nowPlayingVod = null;
      watchMenuOpen = false;
      watchStallOpen = false;
      notifyListeners();
    }
  }

  /// YouTube trailers open in the system/YouTube client (TiviMate does this).
  /// Direct HLS/file URLs still go through mpv.
  Future<String?> watchTrailer(VodInfo info) async {
    final uri = info.trailerUri;
    if (uri == null) return 'No trailer for this title.';
    if (info.isYoutubeTrailer) {
      final ok = await openExternalUrl(uri);
      if (ok) return null;
      return 'Could not open YouTube. Try Desktop Mode, or install a browser.';
    }
    if (_watchInFlight || externalMpv.isRunning) {
      debugPrint('sdtv: watchTrailer ignored (already watching)');
      return null;
    }
    watchingVod = true;
    nowPlaying = null;
    nowPlayingVod = null;
    _watchInFlight = true;
    notifyListeners();
    _startStallWatch();
    try {
      final result = await externalMpv.playFullscreen(
        uri,
        fallbackTitle: '${info.title} trailer',
        vod: true,
      );
      if (result.busy) return null;
      if (!result.started) {
        return result.error ?? 'Trailer failed to start';
      }
      return null;
    } finally {
      _stopStallWatch();
      _watchInFlight = false;
      watchingVod = false;
      watchMenuOpen = false;
      watchStallOpen = false;
      notifyListeners();
    }
  }

  /// Resolve the URL that should be handed to the player engine.
  ///
  /// [extension] is for Xtream live only (`ts` or `m3u8`). Direct M3U URLs
  /// and demo ignore it.
  Uri? resolvePlayUri(LiveChannel channel, {String extension = 'ts'}) {
    if (channel.hasDirectUrl) {
      return Uri.tryParse(channel.streamUrl!.trim());
    }
    if (useDemo || mockCatalog) {
      return Uri.parse(kDemoPlaybackUri);
    }
    final client = _client;
    if (client == null) return null;
    return client.livePlayUrl(channel.streamId, extension: extension);
  }

  /// HLS fallback when primary is Xtream `.ts` (null for M3U/demo).
  Uri? resolvePlayUriFallback(LiveChannel channel) {
    if (channel.hasDirectUrl || useDemo || mockCatalog) return null;
    if (_client == null) return null;
    return resolvePlayUri(channel, extension: 'm3u8');
  }

  /// Phase A/B: mark channel now-playing and run **external mpv** until quit.
  ///
  /// Builds a session playlist from the current category (or favorites) so
  /// channel zap works via IPC and keyboard PGUP/PGDWN inside mpv.
  ///
  /// Xtream: starts with `.ts`, auto-retries `.m3u8` if demux fails.
  ///
  /// Returns an error string if mpv could not start; null on normal exit
  /// or when a session is already watching (re-entry ignored).
  Future<String?> watchChannel(LiveChannel channel) async {
    // Synchronous re-entry guard: A still fires while Flutter is under mpv.
    if (_watchInFlight || externalMpv.isRunning) {
      debugPrint(
        'sdtv: watchChannel ignored (inFlight=$_watchInFlight '
        'mpv=${externalMpv.isRunning})',
      );
      return null;
    }

    _watchInFlight = true;
    watchingVod = false;
    nowPlayingVod = null;
    nowPlaying = channel;
    notifyListeners();
    // Await so a quick exit after play still has prefs flushed.
    try {
      await rememberLastPlayed(channel);
    } catch (e) {
      debugPrint('sdtv: rememberLastPlayed failed: $e');
    }

    try {
      final uri = resolvePlayUri(channel);
      if (uri == null) {
        return 'No playable URL for this channel.';
      }
      final fallback = resolvePlayUriFallback(channel);

      // Zap list = current guide column (favorites or category). Primary = .ts.
      final list = channelsInCategory;
      final entries = <({String title, Uri uri})>[];
      final playable = <LiveChannel>[];
      for (final c in list) {
        final u = resolvePlayUri(c);
        if (u == null) continue;
        playable.add(c);
        entries.add((title: c.name, uri: u));
      }
      if (entries.isEmpty) {
        entries.add((title: channel.name, uri: uri));
        playable.add(channel);
      }

      var start = playable.indexWhere(
        (c) => c.favoriteKey == channel.favoriteKey,
      );
      if (start < 0) {
        // Selected channel not in filtered list — prepend.
        playable.insert(0, channel);
        entries.insert(0, (title: channel.name, uri: uri));
        start = 0;
      }

      _watchList = playable;
      _watchIndex = start;
      _noteChannel(channel);

      // Mini guide once mpv is up (playFullscreen blocks until quit).
      unawaited(_showMiniGuideWhenReady(channel));
      _startStallWatch();

      var result = await externalMpv.playFullscreen(
        uri,
        playlist: entries,
        startIndex: start,
        fallbackUrl: fallback,
        fallbackTitle: channel.name,
      );

      // Process died immediately (mpv rejected .ts) — one restart on .m3u8.
      if (result.failedFast && fallback != null && !result.userQuit) {
        debugPrint('sdtv: mpv exited fast on .ts — restarting with .m3u8');
        final hlsEntries = <({String title, Uri uri})>[];
        for (final c in playable) {
          final u = resolvePlayUriFallback(c) ?? resolvePlayUri(c);
          if (u == null) continue;
          hlsEntries.add((title: c.name, uri: u));
        }
        if (hlsEntries.isEmpty) {
          hlsEntries.add((title: channel.name, uri: fallback));
        }
        var hlsStart = playable.indexWhere(
          (c) => c.favoriteKey == channel.favoriteKey,
        );
        if (hlsStart < 0) hlsStart = 0;
        if (hlsStart >= hlsEntries.length) hlsStart = 0;
        result = await externalMpv.playFullscreen(
          fallback,
          playlist: hlsEntries,
          startIndex: hlsStart,
        );
      }

      if (result.busy) {
        return null;
      }
      if (!result.started) {
        return result.error ?? 'mpv failed to start';
      }
      // Only bounce a snack if mpv died fast *and* logs look like a real
      // stream error — not Steam "ld.so gameoverlay" noise.
      if (result.failedFast &&
          !result.userQuit &&
          externalMpv.hasMeaningfulStreamError) {
        final hint = externalMpv.playbackErrorHint(channelName: channel.name);
        return hint.split('\n').take(2).join(' · ');
      }
      return null;
    } finally {
      _stopStallWatch();
      _watchInFlight = false;
      nowPlaying = null;
      _watchList = const [];
      _watchIndex = 0;
      watchMenuOpen = false;
      watchStallOpen = false;
      watchMenuIndex = 0;
      notifyListeners();
    }
  }

  Future<void> stopPlayback({bool notify = true}) async {
    try {
      await externalMpv.stop();
    } catch (e, st) {
      debugPrint('sdtv: stopPlayback error: $e\n$st');
    }
    _stopStallWatch();
    _watchInFlight = false;
    nowPlaying = null;
    _watchList = const [];
    _watchIndex = 0;
    watchMenuOpen = false;
    watchStallOpen = false;
    watchMenuIndex = 0;
    if (notify) notifyListeners();
  }

  Future<void> signOut() async {
    try {
      await stopPlayback(notify: false);
    } catch (_) {}
    try {
      if (_client is HttpXtreamClient) {
        (_client as HttpXtreamClient).close();
      }
    } catch (e, st) {
      debugPrint('sdtv: client close error: $e\n$st');
    }
    _client = null;
    userInfo = null;
    categories = const [];
    allChannels = const [];
    selectedCategoryId = null;
    _favoriteKeys = const [];
    _hiddenCategoryIds = {};
    _categoryOrders.clear();
    _unsavedOrders.clear();
    _watchedKeys.clear();
    lastPlayedCategoryId = null;
    lastPlayedFavoriteKey = null;
    lastPlayedName = null;
    useDemo = true;
    mockCatalog = true;
    useM3u = false;
    m3uPlaylistUrl = null;
    vodDetailItem = null;
    vodDetail = null;
    vodDetailLoading = false;
    _vodInfoCache.clear();
    seriesCategories = const [];
    allSeries = const [];
    selectedSeriesCategoryId = null;
    seriesCatalogReady = false;
    seriesError = null;
    seriesDetailItem = null;
    seriesCatalog = null;
    nowPlayingEpisode = null;
    nowPlayingSeries = null;
    _seriesInfoCache.clear();
    _clearShortEpgCache();
    try {
      await _settings.clearSession();
    } catch (e, st) {
      debugPrint('sdtv: clearSession error: $e\n$st');
    }
    phase = SessionPhase.login;
    errorMessage = null;
    notifyListeners();
  }

  bool _envFlag(String name) {
    final compile = String.fromEnvironment(name, defaultValue: '');
    if (compile == '1' || compile.toLowerCase() == 'true') return true;
    if (kIsWeb) return false;
    final v = Platform.environment[name]?.toLowerCase();
    return v == '1' || v == 'true' || v == 'yes';
  }

  /// True when env is explicitly 0/false/no (used for legacy SDTV_ALLOW_LIVE=0).
  bool _envIsFalse(String name) {
    if (kIsWeb) return false;
    final compile = String.fromEnvironment(name, defaultValue: '');
    if (compile == '0' || compile.toLowerCase() == 'false') return true;
    final v = Platform.environment[name]?.toLowerCase();
    return v == '0' || v == 'false' || v == 'no';
  }

  @override
  void dispose() {
    _hudToastTimer?.cancel();
    _categoryOrderSave?.cancel();
    _epgGen++;
    unawaited(_epgDisk.close());
    unawaited(_pauseSub?.cancel());
    unawaited(_screensaver.dispose());
    unawaited(_sleep.dispose());
    if (_client is HttpXtreamClient) {
      (_client as HttpXtreamClient).close();
    }
    super.dispose();
  }
}
