import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../services/artwork_cache.dart';
import '../../state/home_rows.dart';
import 'epg_guide_pane.dart' show ChannelLogo;
import 'keep_visible.dart';
import 'vod_poster_tile.dart';

/// Poster width on the Home rows (a little narrower than the grids', so
/// more of the next row shows).
const kHomePosterWidth = 136.0;

/// The Home tab: rows of titles and channels, Netflix-style. The pad moves
/// ↑↓ between rows and ←→ along one; [rowIndex] / [colOf] are the cursor.
class HomePane extends StatelessWidget {
  const HomePane({
    super.key,
    required this.rows,
    required this.rowIndex,
    required this.colOf,
    required this.focused,
    required this.onTap,
    required this.artCache,
    required this.artScope,
    this.watched,
    this.favorited,
    this.loading = false,
  });

  final List<HomeRow> rows;
  final int rowIndex;
  final int Function(HomeRow row) colOf;

  /// The cursor is in the rows (not on the tabs above).
  final bool focused;
  final void Function(int row, int col) onTap;
  final ArtworkCache artCache;
  final String artScope;
  final bool Function(HomeItem item)? watched;
  final bool Function(HomeItem item)? favorited;

  /// Movies / TV Shows are still loading (rows may be missing).
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (rows.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                loading ? Icons.hourglass_top : Icons.home_outlined,
                size: 48,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 12),
              Text(
                loading
                    ? 'Loading movies and shows…'
                    : 'Watch something or star favorites (Y) and they '
                          'show up here, with what your provider added '
                          'lately.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
      );
    }
    // PageStorageKeys: Home is rebuilt when a title page closes and must
    // come back scrolled to the cursor (its row may not even be built at
    // offset 0, so it can't scroll itself into view).
    return KeyedSubtree(
      key: const ValueKey('home-pane'),
      child: ListView.builder(
        key: const PageStorageKey<String>('home-rows'),
        // Every row built (there are ~10; their posters stay lazy), so the
        // cursor's row can always scroll itself into view, even on a jump
        // (B to the top row) from far below.
        scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
        itemCount: rows.length,
        itemBuilder: (context, r) {
          final row = rows[r];
          final col = colOf(row).clamp(0, row.items.length - 1);
          final channels = row.items.first is HomeChannel;
          // The cursor's row goes to the top, title and all.
          return KeepVisible(
            active: focused && r == rowIndex,
            alignment: 0,
            nearestOnly: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 2, bottom: 8),
                    child: Text(
                      row.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: focused && r == rowIndex
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: channels ? 116 : kHomePosterWidth * 1.5 + 60,
                    child: ListView.separated(
                      key: PageStorageKey<String>('home-row-${row.id}'),
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      itemCount: row.items.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, c) {
                        final item = row.items[c];
                        final selected = r == rowIndex && c == col;
                        final isFocused = focused && selected;
                        final tile = switch (item) {
                          HomeChannel(:final channel) => _ChannelCard(
                            name: channel.name,
                            logo: ChannelLogo(
                              channel: channel,
                              cache: artCache,
                              scope: artScope,
                              width: 120,
                              height: 56,
                            ),
                            focused: isFocused,
                            onTap: () => onTap(r, c),
                          ),
                          HomeMovie(:final movie, :final progress) =>
                            VodPosterTile(
                              title: movie.name,
                              selected: false,
                              focused: isFocused,
                              progress: progress.clamp(0.0, 1.0),
                              watched: watched?.call(item) ?? false,
                              favorited: favorited?.call(item) ?? false,
                              posterUrl: movie.streamIcon,
                              artId: '${movie.streamId}',
                              artScope: artScope,
                              artCache: artCache,
                              onTap: () => onTap(r, c),
                            ),
                          HomeShow(:final show, :final next) => VodPosterTile(
                            title: show.name,
                            subtitle: next.isEmpty ? null : next,
                            selected: false,
                            focused: isFocused,
                            watched: watched?.call(item) ?? false,
                            favorited: favorited?.call(item) ?? false,
                            posterUrl: show.cover,
                            artId: 's:${show.seriesId}',
                            artScope: artScope,
                            artCache: artCache,
                            onTap: () => onTap(r, c),
                          ),
                        };
                        return KeepVisible(
                          active: isFocused,
                          alignment: 0.5,
                          nearestOnly: true,
                          child: SizedBox(
                            width: channels ? 180 : kHomePosterWidth,
                            child: tile,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ChannelCard extends StatelessWidget {
  const _ChannelCard({
    required this.name,
    required this.logo,
    required this.focused,
    required this.onTap,
  });

  final String name;
  final Widget logo;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(kPosterRadius),
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(kPosterRadius),
          border: Border.all(
            color: focused ? Colors.white : Colors.transparent,
            width: 3,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        child: Column(
          children: [
            Expanded(child: Center(child: logo)),
            const SizedBox(height: 6),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
