import 'package:flutter/widgets.dart';

/// Direct callbacks for couch chrome (bypasses Intent / Actions lookup quirks).
///
/// Pad events call these directly rather than going through
/// [Actions.maybeInvoke], which needs a focused context to find a handler.
class SdtvInputCallbacks extends InheritedWidget {
  const SdtvInputCallbacks({
    super.key,
    required this.onConfirm,
    required this.onBack,
    required this.onMenu,
    this.onFavorite,
    this.onMute,
    this.onView,
    this.onDirection,
    this.onPageUp,
    this.onPageDown,
    required super.child,
  });

  final VoidCallback? onConfirm;
  final VoidCallback? onBack;
  final VoidCallback? onMenu;
  final VoidCallback? onFavorite;
  final VoidCallback? onMute;

  /// View / Select; null → [onMenu].
  final VoidCallback? onView;

  /// D-pad / stick. When set, gamepad binding calls this instead of Actions.
  final void Function(TraversalDirection direction)? onDirection;

  /// LB / PageUp.
  final VoidCallback? onPageUp;

  /// RB / PageDown.
  final VoidCallback? onPageDown;

  static SdtvInputCallbacks? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<SdtvInputCallbacks>();
  }

  static SdtvInputCallbacks? of(BuildContext context) {
    return maybeOf(context);
  }

  @override
  bool updateShouldNotify(SdtvInputCallbacks oldWidget) {
    return onConfirm != oldWidget.onConfirm ||
        onBack != oldWidget.onBack ||
        onMenu != oldWidget.onMenu ||
        onFavorite != oldWidget.onFavorite ||
        onMute != oldWidget.onMute ||
        onView != oldWidget.onView ||
        onDirection != oldWidget.onDirection ||
        onPageUp != oldWidget.onPageUp ||
        onPageDown != oldWidget.onPageDown;
  }
}

/// Registry of login/form [FocusNode]s that should use Tab-style traversal.
class SdtvTextFocusRegistry {
  static final Set<FocusNode> nodes = <FocusNode>{};

  static void register(FocusNode node) => nodes.add(node);
  static void unregister(FocusNode node) => nodes.remove(node);

  static bool get primaryIsTextField {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (nodes.contains(primary)) return true;
    for (final n in nodes) {
      if (primary == n ||
          primary.ancestors.contains(n) ||
          n.descendants.contains(primary)) {
        return true;
      }
    }
    return false;
  }

  /// True when the primary focus is inside any [EditableText] (a
  /// `TextField`), registered or not.
  ///
  /// Use this only to let printable keys (M, F, /, Space) reach the field.
  /// Pad and arrow routing keeps using [primaryIsTextField], so forms that do
  /// not register their fields (login) keep their D-pad navigation.
  static bool get primaryIsEditableText {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }
}
