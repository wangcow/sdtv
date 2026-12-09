import 'package:flutter/material.dart';

import '../../services/artwork_cache.dart';
import '../vod_grid.dart';
import 'cached_artwork.dart';

/// Corner radius of a poster (art, focus ring and shadow alike).
const kPosterRadius = 8.0;

/// Movie poster tile. Provider art fills in via [ArtworkCache]; monogram
/// placeholder until then.
class VodPosterTile extends StatelessWidget {
  const VodPosterTile({
    super.key,
    required this.title,
    required this.selected,
    required this.focused,
    required this.onTap,
    this.subtitle,
    this.progress = 0,
    this.watched = false,
    this.favorited = false,
    this.posterUrl = '',
    this.artId = '',
    this.artScope = '',
    this.artCache,
  });

  final String title;
  final String? subtitle;
  final bool selected;
  final bool focused;
  final VoidCallback onTap;
  final String posterUrl;
  final String artId;
  final String artScope;
  final ArtworkCache? artCache;

  /// 0–1 continue-watching bar on the poster. 0 hides it.
  final double progress;

  /// Finished this title (movie, or every episode of a show).
  final bool watched;

  /// Starred in ★ Favorites.
  final bool favorited;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = focused || selected;
    final ring = focused
        ? Colors.white
        : selected
        ? theme.colorScheme.primary.withValues(alpha: 0.55)
        : Colors.transparent;
    final letters = _monogram(title);

    return GestureDetector(
      onTap: onTap,
      child: AnimatedScale(
        duration: const Duration(milliseconds: 100),
        scale: focused ? 1.04 : 1.0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: kVodPosterAspect,
              // The poster fills a rounded box edge to edge, and the focus
              // ring is painted on top of it with the same radius. A border
              // on the box itself inset the art inside a curve it didn't
              // follow, leaving a notch at each corner.
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(kPosterRadius),
                  boxShadow: focused
                      ? const [
                          BoxShadow(
                            color: Color(0x99000000),
                            blurRadius: 18,
                            offset: Offset(0, 6),
                          ),
                        ]
                      : null,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(kPosterRadius),
                  border: Border.all(
                    color: ring,
                    width: focused ? 3 : 2,
                    strokeAlign: BorderSide.strokeAlignInside,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(kPosterRadius),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color:
                            Color.lerp(
                              theme.colorScheme.surfaceContainerHighest,
                              theme.colorScheme.primary,
                              0.12,
                            ) ??
                            theme.colorScheme.surfaceContainerHighest,
                      ),
                      Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.movie_outlined,
                              size: 36,
                              color: theme.colorScheme.onSurface.withValues(
                                alpha: 0.45,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              letters,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (artCache != null && posterUrl.trim().isNotEmpty)
                        Positioned.fill(
                          child: CachedArtwork(
                            cache: artCache!,
                            scope: artScope,
                            kind: ArtworkCache.kindVod,
                            id: artId,
                            url: posterUrl,
                            fit: BoxFit.cover,
                            placeholder: const SizedBox.expand(),
                          ),
                        ),
                      if (watched)
                        Positioned.fill(
                          child: WatchedArtScrim(lifted: focused || selected),
                        ),
                      if (progress > 0.02)
                        Align(
                          alignment: Alignment.bottomCenter,
                          child: LinearProgressIndicator(
                            value: progress.clamp(0.0, 1.0),
                            minHeight: 4,
                            backgroundColor: Colors.black38,
                          ),
                        ),
                      if (favorited)
                        const Positioned(
                          top: 6,
                          left: 6,
                          child: FavoriteStarMark(),
                        ),
                      if (watched)
                        const Positioned(
                          top: 6,
                          right: 6,
                          child: WatchedCheckMark(),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                height: 1.15,
                color: focused
                    ? theme.colorScheme.primary
                    : (watched && !selected)
                    ? theme.colorScheme.onSurface.withValues(alpha: 0.55)
                    : theme.colorScheme.onSurface,
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty)
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Amber star on a dark disc — readable on any poster.
class FavoriteStarMark extends StatelessWidget {
  const FavoriteStarMark({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    final iconSize = (size * 0.72).clamp(12.0, 22.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.78),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white24, width: 1),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
      ),
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          child: Icon(
            Icons.star_rounded,
            size: iconSize,
            color: const Color(0xFFFBBF24),
          ),
        ),
      ),
    );
  }
}

/// Dark veil over finished artwork.
///
/// Idle tiles are dimmed so unwatched posters stay the bright ones. The
/// cursor ([lifted]) keeps the art readable and the check stays on top.
class WatchedArtScrim extends StatelessWidget {
  const WatchedArtScrim({super.key, this.lifted = false});

  final bool lifted;

  static const idleAlpha = 0.48;
  static const liftedAlpha = 0.16;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: lifted ? liftedAlpha : idleAlpha),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Green check on a dark disc — readable on any poster.
class WatchedCheckMark extends StatelessWidget {
  const WatchedCheckMark({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    final iconSize = (size * 0.72).clamp(12.0, 22.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.78),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white24, width: 1),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
      ),
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          child: Icon(
            Icons.check_rounded,
            size: iconSize,
            color: const Color(0xFF4ADE80),
          ),
        ),
      ),
    );
  }
}

String _monogram(String title) {
  final cleaned = title.replaceAll(RegExp(r'^\d+\.\s*'), '').trim();
  if (cleaned.isEmpty) return '·';
  final parts = cleaned
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.length == 1) {
    final w = parts.first;
    return w.length >= 2 ? w.substring(0, 2).toUpperCase() : w.toUpperCase();
  }
  return (parts[0][0] + parts[1][0]).toUpperCase();
}
