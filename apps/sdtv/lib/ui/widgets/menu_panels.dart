import 'package:flutter/material.dart';

/// One row of the ☰ menu or the Settings page.
class MenuEntry {
  const MenuEntry(
    this.id,
    this.icon,
    this.title, {
    this.subtitle,
    this.section,
    this.danger = false,
    this.value,
    this.opens = false,
  });

  final String id;
  final IconData icon;
  final String title;

  /// Current value / detail under the title (Settings).
  final String? subtitle;

  /// Section heading shown above the first row of a section (Settings).
  final String? section;

  /// Destructive (Sign out): red when focused.
  final bool danger;

  /// Settings: the current choice, shown on the right. ←→ (and A) change it.
  final String? value;

  /// Settings: A opens a page (shows ›), rather than acting in place.
  final bool opens;
}

/// ☰ menu: a slim panel on the left edge, TiviMate-style. No animations
/// (pad-driven, and it opens over a static guide).
class SideMenu extends StatelessWidget {
  const SideMenu({
    super.key,
    required this.entries,
    required this.selected,
    required this.accountLine,
    required this.onTap,
    required this.onDismiss,
  });

  final List<MenuEntry> entries;
  final int selected;

  /// e.g. `mock_user · DEMO`
  final String accountLine;
  final ValueChanged<int> onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: onDismiss,
            child: const ColoredBox(color: Color(0x8C000000)),
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 340,
          child: Material(
            color: scheme.surfaceContainerLow,
            elevation: 16,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'sdtv',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(
                          Icons.account_circle_outlined,
                          size: 18,
                          color: scheme.outline,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            accountLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: scheme.onSurface.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    for (var i = 0; i < entries.length; i++)
                      _Row(
                        entry: entries[i],
                        focused: i == selected,
                        onTap: () => onTap(i),
                      ),
                    const Spacer(),
                    Text(
                      'A select  ·  B close',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurface.withValues(alpha: 0.5),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Full-screen Settings, TiviMate-style: grouped rows with their current
/// value underneath. Sub-panels (playlists, categories, about) open on top.
/// A run of Settings rows under one heading.
class SettingsSection {
  const SettingsSection(this.title, this.first, this.count);

  final String title;

  /// Index in the flat entry list of the section's first row.
  final int first;
  final int count;

  bool contains(int i) => i >= first && i < first + count;
}

/// Groups [entries] by [MenuEntry.section] (set on each section's first row).
List<SettingsSection> settingsSections(List<MenuEntry> entries) {
  final out = <SettingsSection>[];
  var title = '';
  var first = 0;
  for (var i = 0; i < entries.length; i++) {
    final s = entries[i].section;
    if (s != null && i > 0) {
      out.add(SettingsSection(title, first, i - first));
      first = i;
    }
    if (s != null) title = s;
  }
  if (entries.isNotEmpty) {
    out.add(SettingsSection(title, first, entries.length - first));
  }
  return out;
}

/// Settings: sections on the left, the selected section's rows on the right.
///
/// ↑↓ moves through every row (crossing into the next section), ←→ change a
/// row's value, LB/RB jump between sections. The left column follows the
/// selection; it needs no focus of its own.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.entries,
    required this.selected,
    required this.onTap,
    this.inRows = true,
    this.onTapSection,
  });

  final List<MenuEntry> entries;
  final int selected;
  final ValueChanged<int> onTap;

  /// The pad is in the rows; false: in the section list on the left.
  final bool inRows;

  /// Mouse / touch on a section name (its first row's index).
  final ValueChanged<int>? onTapSection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sections = settingsSections(entries);
    final current = sections.firstWhere(
      (s) => s.contains(selected),
      orElse: () =>
          sections.isEmpty ? const SettingsSection('', 0, 0) : sections.first,
    );
    return Material(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(28, 18, 28, 14),
            color: scheme.surfaceContainerLow,
            child: Row(
              children: [
                Icon(Icons.settings_outlined, color: scheme.primary, size: 28),
                const SizedBox(width: 12),
                Text(
                  'Settings',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 260,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
                    children: [
                      for (final sec in sections)
                        _SectionTab(
                          title: sec.title,
                          selected: identical(sec, current),
                          focused: identical(sec, current) && !inRows,
                          onTap: () => (onTapSection ?? onTap)(sec.first),
                        ),
                    ],
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  color: scheme.outline.withValues(alpha: 0.3),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 880),
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(36, 20, 36, 24),
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
                            child: Text(
                              current.title,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          for (
                            var i = current.first;
                            i < current.first + current.count;
                            i++
                          )
                            _KeepVisible(
                              active: i == selected,
                              child: _SettingRow(
                                entry: entries[i],
                                focused: inRows && i == selected,
                                onTap: () => onTap(i),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            color: scheme.surfaceContainerLow,
            alignment: Alignment.centerLeft,
            child: Text(
              inRows
                  ? '↑↓ move  ·  ←→ change  ·  A select  ·  B sections'
                  : '↑↓ section  ·  A / → open  ·  B close',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A section name in the Settings left column.
class _SectionTab extends StatelessWidget {
  const _SectionTab({
    required this.title,
    required this.selected,
    required this.focused,
    required this.onTap,
  });

  final String title;

  /// The section shown on the right.
  final bool selected;

  /// The pad is on this section name.
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: focused
              ? scheme.primary
              : selected
              ? scheme.primary.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: selected ? scheme.primary : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            color: focused
                ? scheme.onPrimary
                : selected
                ? scheme.onSurface
                : scheme.onSurface.withValues(alpha: 0.6),
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// One Settings row: icon, title, a line of help, and on the right either
/// the current value (‹ value › when focused) or › for a row that opens a
/// page.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.entry,
    required this.focused,
    required this.onTap,
  });

  final MenuEntry entry;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final danger = entry.danger;
    final bg = focused
        ? (danger ? scheme.error : scheme.primary)
        : scheme.surfaceContainerHigh;
    final fg = focused
        ? (danger ? scheme.onError : scheme.onPrimary)
        : (danger ? scheme.error : scheme.onSurface);
    final sub = entry.subtitle;
    final value = entry.value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(entry.icon, color: fg, size: 24),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: fg,
                        fontWeight: focused ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                    if (sub != null && sub.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: fg.withValues(alpha: focused ? 0.85 : 0.6),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (value != null) ...[
                const SizedBox(width: 16),
                _ValueChip(value: value, focused: focused, fg: fg),
              ] else if (entry.opens)
                Icon(
                  Icons.chevron_right_rounded,
                  color: fg.withValues(alpha: 0.7),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A Settings value: plain text, with ‹ › round it on the focused row.
class _ValueChip extends StatelessWidget {
  const _ValueChip({
    required this.value,
    required this.focused,
    required this.fg,
  });

  final String value;
  final bool focused;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The arrows always take their space, so values line up down the page
    // and don't shift when a row gains focus.
    Widget arrow(IconData icon) => Icon(
      icon,
      size: 22,
      color: focused ? fg.withValues(alpha: 0.7) : Colors.transparent,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        arrow(Icons.chevron_left_rounded),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 120),
          child: Text(
            value,
            key: ValueKey('setting-value-$value'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        arrow(Icons.chevron_right_rounded),
      ],
    );
  }
}

/// Scrolls the list so [child] is on screen while [active] (the row the
/// pad has selected). Settings is taller than a 720p screen.
class _KeepVisible extends StatefulWidget {
  const _KeepVisible({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<_KeepVisible> createState() => _KeepVisibleState();
}

class _KeepVisibleState extends State<_KeepVisible> {
  @override
  void initState() {
    super.initState();
    if (widget.active) _reveal();
  }

  @override
  void didUpdateWidget(_KeepVisible old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.5,
        duration: const Duration(milliseconds: 120),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Row extends StatelessWidget {
  const _Row({required this.entry, required this.focused, required this.onTap});

  final MenuEntry entry;
  final bool focused;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final danger = entry.danger;
    final bg = focused
        ? (danger ? scheme.error : scheme.primary)
        : Colors.transparent;
    final fg = focused
        ? (danger ? scheme.onError : scheme.onPrimary)
        : (danger ? scheme.error : scheme.onSurface);
    final sub = entry.subtitle;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(entry.icon, color: fg, size: 24),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: fg,
                        fontWeight: focused ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                    if (sub != null && sub.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: fg.withValues(alpha: focused ? 0.85 : 0.6),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Settings → Manage categories: full screen like Settings. X hides or
/// shows the focused category; A picks it up so ↑↓ move it, A / B drop it.
class ManageCategoriesPage extends StatelessWidget {
  const ManageCategoriesPage({
    super.key,
    required this.tabs,
    required this.tab,
    this.loading = false,
    required this.names,
    required this.hidden,
    required this.selected,
    required this.moving,
    required this.scrollController,
    required this.onTap,
  });

  /// Fixed row height (scroll math in the page uses it).
  static const rowExtent = 62.0;

  /// Gap above the first row (also scroll math).
  static const listTop = 14.0;

  /// Section tabs (Live TV / Movies / TV Shows) and the one shown.
  final List<String> tabs;
  final int tab;

  /// The shown section's categories are still loading.
  final bool loading;

  final List<String> names;
  final List<bool> hidden;
  final int selected;

  /// The focused row is picked up: ↑↓ move it.
  final bool moving;
  final ScrollController scrollController;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hiddenCount = hidden.where((h) => h).length;
    return Material(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(28, 18, 28, 14),
            color: scheme.surfaceContainerLow,
            child: Row(
              children: [
                Icon(Icons.category_outlined, color: scheme.primary, size: 28),
                const SizedBox(width: 12),
                Text(
                  'Manage categories',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 28),
                for (var i = 0; i < tabs.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _Tab(label: tabs[i], selected: i == tab),
                  ),
                const Spacer(),
                Text(
                  '${names.length} categories'
                  '${hiddenCount > 0 ? '  ·  $hiddenCount hidden' : ''}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: names.isEmpty
                ? Center(
                    child: Text(
                      loading ? 'Loading…' : 'No categories from the provider.',
                      style: theme.textTheme.bodyLarge,
                    ),
                  )
                : Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: ListView.builder(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(28, listTop, 28, 24),
                        itemExtent: rowExtent,
                        itemCount: names.length,
                        itemBuilder: (context, i) => _CategoryRow(
                          name: names[i],
                          hidden: hidden[i],
                          focused: i == selected,
                          moving: moving && i == selected,
                          onTap: () => onTap(i),
                        ),
                      ),
                    ),
                  ),
          ),
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            color: scheme.surfaceContainerLow,
            alignment: Alignment.centerLeft,
            child: Text(
              moving
                  ? '↑↓ move category  ·  A / B drop'
                  : '↑↓ choose  ·  A move  ·  X hide / show  ·  '
                        '${tabs.length > 1 ? 'LB/RB section  ·  ' : ''}B back',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.name,
    required this.hidden,
    required this.focused,
    required this.moving,
    required this.onTap,
  });

  final String name;
  final bool hidden;
  final bool focused;
  final bool moving;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = moving
        ? scheme.tertiary
        : focused
        ? scheme.primary
        : scheme.surfaceContainerHigh;
    final fg = moving
        ? scheme.onTertiary
        : focused
        ? scheme.onPrimary
        : scheme.onSurface.withValues(alpha: hidden ? 0.45 : 1);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(
                moving ? Icons.swap_vert_rounded : Icons.drag_indicator_rounded,
                color: fg.withValues(alpha: moving ? 1 : 0.5),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: fg,
                    fontWeight: focused ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
              ),
              if (hidden)
                Row(
                  children: [
                    Icon(Icons.visibility_off_outlined, size: 18, color: fg),
                    const SizedBox(width: 6),
                    Text(
                      'Hidden',
                      style: theme.textTheme.labelLarge?.copyWith(color: fg),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.label, required this.selected});

  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: selected ? scheme.primary : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelLarge?.copyWith(
          color: selected ? scheme.onPrimary : scheme.onSurface,
          fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
    );
  }
}

/// Settings → Ratings: a box for one API key. Type with the Steam keyboard
/// (STEAM + X) or paste; B or Enter saves and closes. Empty turns it off.
class ApiKeyEntryPage extends StatelessWidget {
  const ApiKeyEntryPage({
    super.key,
    required this.title,
    required this.help,
    required this.controller,
    required this.focusNode,
    required this.onSubmit,
  });

  final String title;
  final String help;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surface,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  help,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: controller,
                  focusNode: focusNode,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                  ),
                  decoration: InputDecoration(
                    hintText: 'Paste or type the key',
                    filled: true,
                    fillColor: scheme.surfaceContainerHighest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: scheme.primary, width: 2),
                    ),
                  ),
                  onSubmitted: (_) => onSubmit(),
                ),
                const SizedBox(height: 16),
                Text(
                  'STEAM + X keyboard  ·  B or Enter save  ·  '
                  'empty turns it off',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
