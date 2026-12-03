import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sdtv_input/sdtv_input.dart';

/// The login form's fields are not in [SdtvTextFocusRegistry] (that would
/// hand their D-pad to the on-screen keyboard). Typing a server URL into
/// them must still work: "m" and "/" are mute and search shortcuts.
void main() {
  late int mutes;
  late int searches;
  late int favorites;
  late TextEditingController text;
  late FocusNode fieldFocus;
  late FocusNode buttonFocus;

  setUp(() {
    mutes = 0;
    searches = 0;
    favorites = 0;
    text = TextEditingController();
    fieldFocus = FocusNode(debugLabel: 'url');
    buttonFocus = FocusNode(debugLabel: 'button');
  });

  tearDown(() {
    text.dispose();
    fieldFocus.dispose();
    buttonFocus.dispose();
  });

  Widget app() => MaterialApp(
    home: Shortcuts(
      shortcuts: sdtvNavigationShortcuts(),
      child: Actions(
        actions: <Type, Action<Intent>>{
          SdtvMuteIntent: CallbackAction<SdtvMuteIntent>(
            onInvoke: (_) => mutes++,
          ),
          SdtvSearchIntent: CallbackAction<SdtvSearchIntent>(
            onInvoke: (_) => searches++,
          ),
          SdtvFavoriteIntent: CallbackAction<SdtvFavoriteIntent>(
            onInvoke: (_) => favorites++,
          ),
        },
        child: Material(
          child: Column(
            children: [
              TextField(controller: text, focusNode: fieldFocus),
              Focus(focusNode: buttonFocus, child: const SizedBox(height: 10)),
            ],
          ),
        ),
      ),
    ),
  );

  testWidgets('an unregistered TextField gets m, f, / and Space', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    fieldFocus.requestFocus();
    await tester.pump();

    expect(SdtvTextFocusRegistry.primaryIsTextField, isFalse);
    expect(SdtvTextFocusRegistry.primaryIsEditableText, isTrue);

    // On Linux the character reaches the field through the text-input
    // channel only if no shortcut handled the key event, so "not handled" is
    // what lets the URL be typed. (Key events in tests never insert text.)
    for (final (key, ch) in [
      (LogicalKeyboardKey.keyM, 'm'),
      (LogicalKeyboardKey.keyF, 'f'),
      (LogicalKeyboardKey.slash, '/'),
      (LogicalKeyboardKey.space, ' '),
    ]) {
      final handled = await tester.sendKeyEvent(key, character: ch);
      expect(handled, isFalse, reason: '"$ch" was swallowed by a shortcut');
    }
    await tester.pump();

    expect(mutes, 0);
    expect(searches, 0);
    expect(favorites, 0);
  });

  testWidgets('outside a text field, m and / are still shortcuts', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    buttonFocus.requestFocus();
    await tester.pump();

    expect(SdtvTextFocusRegistry.primaryIsEditableText, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyM, character: 'm');
    await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
    await tester.pump();

    expect(mutes, 1);
    expect(searches, 1);
  });
}
