import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/ui/widgets/player_chrome.dart';

/// Alpha of the bottom-left pixel of a band of [height] (as on the Deck,
/// where text made the bottom band 219.15 px tall), captured like the HUD.
Future<int> _lastRowAlpha(
  WidgetTester tester,
  double height, {
  required bool snap,
  double ratio = 1,
}) async {
  final key = GlobalKey();
  final content = SizedBox(width: 40, height: height);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(devicePixelRatio: ratio),
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: key,
          child: DecoratedBox(
            decoration: const BoxDecoration(color: Color(0xE6000000)),
            child: snap ? WholePixelHeight(child: content) : content,
          ),
        ),
      ),
    ),
  );
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late int alpha;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: ratio);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final row = image.height - 1;
    alpha = bytes!.getUint8((row * image.width) * 4 + 3);
    image.dispose();
  });
  return alpha;
}

void main() {
  testWidgets('WholePixelHeight rounds a height up to a whole pixel', (
    tester,
  ) async {
    for (final (h, want) in [(219.15, 220.0), (170.0, 170.0), (0.4, 1.0)]) {
      final key = GlobalKey();
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: Align(
            alignment: Alignment.topLeft,
            child: WholePixelHeight(
              key: key,
              child: SizedBox(width: 10, height: h),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(key)).height, want, reason: '$h');
    }
  });

  testWidgets('a fractional band is fully covered on its last pixel row', (
    tester,
  ) async {
    expect(await _lastRowAlpha(tester, 219.15, snap: true), 0xE6);
    expect(await _lastRowAlpha(tester, 170, snap: true), 0xE6);
  });

  testWidgets('scaled interface: covered in screen pixels at 1.5x', (
    tester,
  ) async {
    // A 1080p TV with the interface laid out at 720p: 147 units = 220.5 px.
    for (final h in [147.0, 219.15, 170.0]) {
      expect(
        await _lastRowAlpha(tester, h, snap: true, ratio: 1.5),
        0xE6,
        reason: '$h',
      );
    }
  });

  testWidgets('without it, the last row of 219.15 px is mostly clear', (
    tester,
  ) async {
    // The bug as seen on the Deck: a 1 px line of video under the band.
    expect(await _lastRowAlpha(tester, 219.15, snap: false), lessThan(0x80));
  });
}
