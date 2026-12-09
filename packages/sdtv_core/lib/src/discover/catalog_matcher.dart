import 'dart:isolate';

import '../models/series.dart';
import '../models/vod_item.dart';
import 'tmdb_title.dart';

/// Finds a TMDB title in the provider's catalog: by TMDB id when the
/// provider sends one, else by cleaned-up title and year. Only titles the
/// provider has come back.
class CatalogMatcher {
  CatalogMatcher({
    required List<VodItem> movies,
    required List<SeriesItem> shows,
  }) : this._fromKeys(
         movies,
         shows,
         _keys([for (final m in movies) m.name], const []),
         _keys(
           [for (final s in shows) s.name],
           [for (final s in shows) s.releaseDate],
         ),
       );

  CatalogMatcher._fromKeys(
    List<VodItem> movies,
    List<SeriesItem> shows,
    List<(String, int)> movieKeys,
    List<(String, int)> showKeys,
  ) {
    for (var i = 0; i < movies.length; i++) {
      final m = movies[i];
      if (m.tmdbId.isNotEmpty) _movieById.putIfAbsent(m.tmdbId, () => m);
      _index(_moviesByTitle, movieKeys[i].$1, (m, movieKeys[i].$2));
    }
    for (var i = 0; i < shows.length; i++) {
      final s = shows[i];
      if (s.tmdbId.isNotEmpty) _showById.putIfAbsent(s.tmdbId, () => s);
      _index(_showsByTitle, showKeys[i].$1, (s, showKeys[i].$2));
    }
  }

  /// Same as the constructor, with the title clean-up (the slow part on a
  /// big catalog: ~0.5s for 75k titles) on another isolate, so the UI
  /// doesn't stall.
  static Future<CatalogMatcher> build({
    required List<VodItem> movies,
    required List<SeriesItem> shows,
  }) async {
    final movieNames = [for (final m in movies) m.name];
    final showNames = [for (final s in shows) s.name];
    final showDates = [for (final s in shows) s.releaseDate];
    final (mk, sk) = await Isolate.run(
      () => (_keys(movieNames, const []), _keys(showNames, showDates)),
    );
    return CatalogMatcher._fromKeys(movies, shows, mk, sk);
  }

  /// (cleaned title, year) per name; [dates] fill in a year the name lacks.
  static List<(String, int)> _keys(List<String> names, List<String> dates) => [
    for (var i = 0; i < names.length; i++)
      (
        normalizeTitle(names[i]),
        switch (yearIn(names[i])) {
          0 when i < dates.length => _leadingYear(dates[i]),
          final y => y,
        },
      ),
  ];

  final _movieById = <String, VodItem>{};
  final _showById = <String, SeriesItem>{};
  final _moviesByTitle = <String, List<(VodItem, int)>>{};
  final _showsByTitle = <String, List<(SeriesItem, int)>>{};

  static void _index<T>(
    Map<String, List<(T, int)>> map,
    String key,
    (T, int) entry,
  ) {
    if (key.isEmpty) return;
    (map[key] ??= []).add(entry);
  }

  VodItem? movie(TmdbTitle t) =>
      _movieById[t.tmdbId] ?? _byTitle(_moviesByTitle, t);

  SeriesItem? show(TmdbTitle t) =>
      _showById[t.tmdbId] ?? _byTitle(_showsByTitle, t);

  static T? _byTitle<T>(Map<String, List<(T, int)>> map, TmdbTitle t) {
    final candidates = <(T, int)>[
      ...?map[normalizeTitle(t.title)],
      if (t.originalTitle.isNotEmpty && t.originalTitle != t.title)
        ...?map[normalizeTitle(t.originalTitle)],
    ];
    if (candidates.isEmpty) return null;
    if (t.year == 0) return candidates.first.$1;
    // Same year (providers are sometimes one off) wins; a title with no
    // year is next; one with another year is a different film (a remake).
    for (final (item, y) in candidates) {
      if (y != 0 && (y - t.year).abs() <= 1) return item;
    }
    for (final (item, y) in candidates) {
      if (y == 0) return item;
    }
    return null;
  }

  /// The TMDB search hit that is [providerName]: same cleaned title
  /// (or original title), and a year within one when both have one.
  static TmdbTitle? bestSearchHit(
    List<TmdbTitle> hits,
    String providerName, {
    int year = 0,
  }) {
    final want = normalizeTitle(providerName);
    if (want.isEmpty) return null;
    bool sameYear(TmdbTitle t) =>
        year == 0 || t.year == 0 || (t.year - year).abs() <= 1;
    for (final t in hits) {
      final names = {normalizeTitle(t.title), normalizeTitle(t.originalTitle)};
      if (names.contains(want) && sameYear(t)) return t;
    }
    return null;
  }

  /// The provider's name without tags or year, for a search box
  /// ("EN - The Batman (2022) 4K" → "The Batman").
  static String searchText(String providerName) {
    var s = providerName;
    for (var i = 0; i < 2; i++) {
      s = s.replaceFirst(_leadTag, '');
    }
    s = s.replaceAll(_brackets, ' ');
    for (var i = 0; i < 3; i++) {
      final next = s.replaceFirst(
        RegExp(_tailTag.pattern, caseSensitive: false),
        '',
      );
      if (next == s) break;
      s = next;
    }
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static final _leadTag = RegExp(
    r'^\s*(?:(?:[A-Z]{2,3}|4K|UHD|FHD|HD|SD|NF|AMZ|DSNP|MULTI)\s*[-:|]\s+'
    r'|[\[|(][^\]|)]{1,12}[\]|)]\s*-?\s*)',
  );
  static final _tailTag = RegExp(
    r'\s*\b(?:4k|uhd|fhd|hd|sd|hdr|multi[- ]?subs?|multi)\s*$',
  );
  static final _brackets = RegExp(r'[\[(][^\])]*[\])]');
  static final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
  static final _yearParen = RegExp(r'[\[(]((?:19|20)\d{2})[\])]');

  /// A title reduced to compare across sources: no language / quality
  /// tags, no "(2022)", lower case, punctuation gone, no leading "the".
  static String normalizeTitle(String raw) {
    var s = raw;
    for (var i = 0; i < 2; i++) {
      s = s.replaceFirst(_leadTag, '');
    }
    s = s.toLowerCase().replaceAll(_brackets, ' ');
    for (var i = 0; i < 3; i++) {
      final next = s.replaceFirst(_tailTag, '');
      if (next == s) break;
      s = next;
    }
    s = s
        .replaceAll('&', ' and ')
        .replaceAll(RegExp("['’`]"), '')
        .replaceAll(_nonWord, ' ')
        .trim();
    if (s.startsWith('the ')) s = s.substring(4);
    return s.replaceAll(RegExp(r'\s+'), ' ');
  }

  /// "(2022)" or "[2022]" in a provider's name; 0 when there is none.
  static int yearIn(String name) {
    final all = _yearParen.allMatches(name).toList();
    return all.isEmpty ? 0 : int.parse(all.last.group(1)!);
  }

  static int _leadingYear(String date) {
    final m = RegExp(r'(19|20)\d{2}').firstMatch(date);
    return m == null ? 0 : int.parse(m.group(0)!);
  }
}
