import 'package:flutter/widgets.dart';

import '../services/display_prefs.dart';

export '../services/display_prefs.dart' show UiSize;

/// How much bigger than 1:1 sdtv is drawn on a screen of [logical] size.
///
/// sdtv's layout was made for the Deck's own 1280×800. On a TV it used to
/// run at 1280×720 and Steam stretched it, so it looked right but blurry.
/// Drawn at the TV's own 1920×1080 it is sharp but two-thirds the size.
/// Above 800 px tall it is now laid out as if 720 px tall and drawn at the
/// real resolution: the old size, without the blur. The Deck's own screen
/// stays 1:1 at Standard.
double uiScaleFor(Size logical, UiSize size) {
  final h = logical.height;
  if (h <= 0) return 1;
  final base = h <= 800 ? 1.0 : h / 720;
  return base * size.factor;
}

/// Lays [child] out at the screen size divided by [uiScaleFor] and draws it
/// scaled up to fill the screen, sharp at full resolution.
///
/// Below it, [MediaQuery] reports the smaller size and a larger
/// devicePixelRatio, so images decode and HUD bitmaps are captured at the
/// screen's real pixels.
class UiScale extends StatelessWidget {
  const UiScale({super.key, required this.size, required this.child});

  final UiSize size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final s = uiScaleFor(mq.size, size);
    if (s == 1 || mq.size.isEmpty) return child;
    final logical = mq.size / s;
    return FittedBox(
      fit: BoxFit.fill,
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: logical,
        child: MediaQuery(
          data: mq.copyWith(
            size: logical,
            devicePixelRatio: mq.devicePixelRatio * s,
            padding: mq.padding / s,
            viewPadding: mq.viewPadding / s,
            viewInsets: mq.viewInsets / s,
            systemGestureInsets: mq.systemGestureInsets / s,
          ),
          child: child,
        ),
      ),
    );
  }
}
