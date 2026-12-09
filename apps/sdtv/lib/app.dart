import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sdtv_input/sdtv_input.dart';

import 'state/session_controller.dart';
import 'theme.dart';
import 'ui/live_browse_page.dart';
import 'ui/ui_scale.dart';
import 'ui/login_page.dart';

class SdtvApp extends StatefulWidget {
  const SdtvApp({super.key, required this.session});

  final SessionController session;

  @override
  State<SdtvApp> createState() => _SdtvAppState();
}

class _SdtvAppState extends State<SdtvApp> {
  @override
  void initState() {
    super.initState();
    widget.session.addListener(_onSession);
    widget.session.bootstrap();
  }

  void _onSession() {
    if (mounted) setState(() {});
  }

  void _onMetricsChanged() {
    // Deck docked → 1080p TV: pass real physical pixels (Gamescope ignores
    // bare fullscreen toggles; geometry needs an explicit size).
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) {
      unawaited(widget.session.externalMpv.notifyDisplayChanged());
      return;
    }
    final size = views.first.physicalSize;
    final w = size.width.round();
    final h = size.height.round();
    if (w < 64 || h < 64) {
      unawaited(widget.session.externalMpv.notifyDisplayChanged());
      return;
    }
    debugPrint('sdtv: metrics → ${w}x$h (refit mpv if watching)');
    unawaited(widget.session.onDisplayChanged(w, h)); // TV off → pause
    unawaited(
      widget.session.externalMpv.notifyDisplayChanged(width: w, height: h),
    );
  }

  @override
  void dispose() {
    widget.session.removeListener(_onSession);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // One joystick owner for the whole app. Pages only push/pop pad layers
    // (SdtvInputScope) so the player never fights browse for /dev/input/js*.
    return SdtvGamepadBinding(
      enabled: sdtvGamepadBindingEnabledByDefault(),
      onMetricsChanged: _onMetricsChanged,
      child: MaterialApp(
        title: 'sdtv',
        debugShowCheckedModeBanner: false,
        theme: sdtvDarkTheme,
        builder: (context, child) =>
            UiScale(size: widget.session.uiSize, child: child!),
        home: _home(),
      ),
    );
  }

  Widget _home() {
    final session = widget.session;
    switch (session.phase) {
      case SessionPhase.boot:
      case SessionPhase.loading:
        return const _BootSplash();
      case SessionPhase.login:
      case SessionPhase.error:
        return LoginPage(session: session);
      case SessionPhase.browse:
        return LiveBrowsePage(session: session);
    }
  }
}

class _BootSplash extends StatelessWidget {
  const _BootSplash();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'sdtv',
              style: theme.textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 24),
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
          ],
        ),
      ),
    );
  }
}
