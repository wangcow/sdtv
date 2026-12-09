import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv/ui/ui_scale.dart';

void main() {
  test('Deck screen stays 1:1; a 1080p TV is laid out at 720p', () {
    expect(uiScaleFor(const Size(1280, 800), UiSize.standard), 1.0);
    expect(uiScaleFor(const Size(1280, 720), UiSize.standard), 1.0);
    expect(uiScaleFor(const Size(1920, 1080), UiSize.standard), 1.5);
    expect(uiScaleFor(const Size(3840, 2160), UiSize.standard), 3.0);
    expect(
      uiScaleFor(const Size(1920, 1080), UiSize.small),
      closeTo(1.275, 1e-9),
    );
    expect(uiScaleFor(const Size(1280, 800), UiSize.small), 0.85);
  });

  test('sizes toggle Standard ↔ Small', () {
    expect(UiSize.standard.next, UiSize.small);
    expect(UiSize.small.next, UiSize.standard);
  });

  testWidgets('on 1080p, children see 1280×720 at 1.5 pixels per unit', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late MediaQueryData seen;
    final key = GlobalKey();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(1920, 1080)),
        child: UiScale(
          size: UiSize.standard,
          child: Builder(
            builder: (context) {
              seen = MediaQuery.of(context);
              return SizedBox.expand(key: key);
            },
          ),
        ),
      ),
    );
    expect(seen.size, const Size(1280, 720));
    expect(seen.devicePixelRatio, 1.5);
    expect(tester.getSize(find.byKey(key)), const Size(1280, 720));
    // Drawn over the whole screen.
    expect(tester.getBottomRight(find.byKey(key)), const Offset(1920, 1080));
  });
}
