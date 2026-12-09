import 'package:flutter/widgets.dart';

/// Scrolls every scrollable around [child] so it is on screen while
/// [active] (the item the pad has selected).
class KeepVisible extends StatefulWidget {
  const KeepVisible({
    super.key,
    required this.active,
    required this.child,
    this.alignment = 0.5,
    this.nearestOnly = false,
  });

  final bool active;
  final Widget child;

  /// Where in the viewport to put it (0 start, 1 end).
  final double alignment;

  /// Scroll only the closest scrollable (a row inside a list scrolls
  /// sideways; the list around it keeps its place).
  final bool nearestOnly;

  @override
  State<KeepVisible> createState() => _KeepVisibleState();
}

class _KeepVisibleState extends State<KeepVisible> {
  @override
  void initState() {
    super.initState();
    if (widget.active) _reveal();
  }

  @override
  void didUpdateWidget(KeepVisible old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.nearestOnly) {
        final ro = context.findRenderObject();
        final pos = Scrollable.maybeOf(context)?.position;
        if (ro == null || pos == null) return;
        pos.ensureVisible(
          ro,
          alignment: widget.alignment,
          duration: const Duration(milliseconds: 120),
        );
        return;
      }
      Scrollable.ensureVisible(
        context,
        alignment: widget.alignment,
        duration: const Duration(milliseconds: 120),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
