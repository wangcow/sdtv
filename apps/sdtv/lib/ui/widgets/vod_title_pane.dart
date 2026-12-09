import 'package:flutter/material.dart';
import 'package:sdtv_core/sdtv_core.dart';

import '../../services/artwork_cache.dart';
import 'cached_artwork.dart';
import 'vod_poster_tile.dart';

/// Right-pane title landing (Movies / TV Shows). Pad-driven actions.
///
/// Deck handheld: copy on the left, 2:3 poster top-right, actions under the
/// poster at the same width. The poster must not stretch with the pane height
/// or [BoxFit.cover] crops letterboxing (e.g. "THE GATES" → "E GAT").
class VodTitlePane extends StatelessWidget {
  const VodTitlePane({
    super.key,
    required this.item,
    required this.info,
    required this.actions,
    required this.actionIndex,
    required this.onAction,
    this.loading = false,
    this.watched = false,
    this.favorited = false,
    this.artCache,
    this.artScope = '',
    this.ratings,
    this.ratingsNote,
  });

  final VodItem item;
  final VodInfo info;
  final List<({String id, String label, IconData icon})> actions;
  final int actionIndex;
  final ValueChanged<String> onAction;
  final bool loading;
  final bool watched;
  final bool favorited;
  final ArtworkCache? artCache;
  final String artScope;

  /// IMDb / Rotten Tomatoes / Metacritic scores (Settings → Ratings).
  final TitleRatings? ratings;

  /// Why there are no scores, when worth saying (bad key, daily limit).
  final String? ratingsNote;

  static const _posterAspect = 2 / 3;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final meta = <String>[
      if (info.released.isNotEmpty) info.released,
      if (info.genre.isNotEmpty) info.genre,
      if (info.durationSecs > 0) _durationLabel(info.durationSecs),
      // The provider's own rating, unless real scores are shown below.
      if (info.rating.isNotEmpty && (ratings?.isEmpty ?? true))
        info.ratingSource.isEmpty
            ? info.rating
            : '${info.rating} · ${info.ratingSource}',
    ];
    final cast = info.billedCast;
    final title = info.title.isEmpty ? item.name : info.title;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 28, 16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Poster size depends on the pane only. It used to shrink when
          // the info load added buttons (Resume, Trailer, …): a visible snap.
          final posterW = _posterWidth(
            paneW: constraints.maxWidth,
            paneH: constraints.maxHeight,
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: posterW,
                child: AspectRatio(
                  aspectRatio: _posterAspect,
                  child: _Poster(
                    url: info.posterUrl.isNotEmpty
                        ? info.posterUrl
                        : item.streamIcon,
                    cache: artCache,
                    scope: artScope,
                    id: '${item.streamId}',
                    watched: watched,
                    favorited: favorited,
                  ),
                ),
              ),
              const SizedBox(width: 32),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.1,
                            ),
                          ),
                        ),
                        if (loading)
                          const Padding(
                            padding: EdgeInsets.only(left: 12, top: 8),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                      ],
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        meta.join('   ·   '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                    if (ratings != null && !ratings!.isEmpty) ...[
                      const SizedBox(height: 12),
                      RatingsRow(ratings: ratings!),
                    ] else if (ratingsNote != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        ratingsNote!,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      info.plot.isEmpty
                          ? (loading ? '' : 'No description from the provider.')
                          : info.plot,
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        height: 1.45,
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.85,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 260,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < actions.length; i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                _ActionTile(
                                  label: actions[i].label,
                                  icon: actions[i].icon,
                                  selected: actionIndex == i,
                                  onTap: () => onAction(actions[i].id),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 28),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (info.director.isNotEmpty)
                                _Credit(
                                  label: 'Director',
                                  value: info.director,
                                ),
                              if (cast.isNotEmpty)
                                _Credit(label: 'Cast', value: cast.join(', ')),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// A 2:3 poster as tall as the pane allows (capped), from pane size only.
  static double _posterWidth({required double paneW, required double paneH}) {
    final fromHeight = paneH.clamp(240.0, 600.0) * _posterAspect;
    final fromWidth = paneW * 0.34;
    return fromHeight.clamp(160.0, fromWidth.clamp(160.0, 400.0));
  }
}

class _Credit extends StatelessWidget {
  const _Credit({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.outline,
              letterSpacing: 1.1,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({
    required this.url,
    this.cache,
    this.scope = '',
    this.id = '',
    this.watched = false,
    this.favorited = false,
  });

  final String url;
  final ArtworkCache? cache;
  final String scope;
  final String id;
  final bool watched;
  final bool favorited;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholder = ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 48,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
        ),
      ),
    );
    final art = (cache != null && url.trim().isNotEmpty)
        ? CachedArtwork(
            cache: cache!,
            scope: scope,
            kind: ArtworkCache.kindVod,
            id: id,
            url: url,
            fit: BoxFit.contain,
            placeholder: placeholder,
          )
        : placeholder;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: art),
            if (watched) const Positioned.fill(child: WatchedArtScrim()),
            if (favorited)
              const Positioned(
                top: 8,
                left: 8,
                child: FavoriteStarMark(size: 28),
              ),
            if (watched)
              const Positioned(
                top: 8,
                right: 8,
                child: WatchedCheckMark(size: 28),
              ),
          ],
        ),
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg = selected
        ? theme.colorScheme.primary
        : theme.colorScheme.surfaceContainerHighest;
    final fg = selected
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 100),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? theme.colorScheme.primaryContainer
                : Colors.transparent,
            width: 3,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, color: fg, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: fg,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _durationLabel(int secs) {
  final h = secs ~/ 3600;
  final m = (secs % 3600) ~/ 60;
  if (h > 0) return '${h}h ${m}m';
  return '${m}m';
}

/// IMDb, Rotten Tomatoes and Metacritic scores as labelled badges.
class RatingsRow extends StatelessWidget {
  const RatingsRow({super.key, required this.ratings});

  final TitleRatings ratings;

  @override
  Widget build(BuildContext context) {
    final rt = int.tryParse(ratings.rottenTomatoes.replaceAll('%', ''));
    final mc = int.tryParse(ratings.metacritic);
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        if (ratings.imdb.isNotEmpty)
          _Badge(
            label: 'IMDb',
            value: ratings.imdb,
            labelBg: const Color(0xFFF5C518),
            labelFg: Colors.black,
          ),
        if (ratings.rottenTomatoes.isNotEmpty)
          _Badge(
            label: 'Rotten Tomatoes',
            value: ratings.rottenTomatoes,
            // Fresh (60%+) red, rotten green, as on the site.
            labelBg: (rt ?? 0) >= 60
                ? const Color(0xFFFA320A)
                : const Color(0xFF0AC855),
            labelFg: Colors.white,
          ),
        if (ratings.metacritic.isNotEmpty)
          _Badge(
            label: 'Metacritic',
            value: ratings.metacritic,
            labelBg: (mc ?? 0) >= 61
                ? const Color(0xFF00CE7A)
                : (mc ?? 0) >= 40
                ? const Color(0xFFFFBD3F)
                : const Color(0xFFFF6874),
            labelFg: Colors.black,
          ),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.value,
    required this.labelBg,
    required this.labelFg,
  });

  final String label;
  final String value;
  final Color labelBg;
  final Color labelFg;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: labelBg,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: labelFg,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          Container(
            color: theme.colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Text(
              value,
              key: ValueKey('rating-$label'),
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
