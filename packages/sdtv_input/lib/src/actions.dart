import 'package:flutter/widgets.dart';

/// Semantic couch actions (hardware-agnostic).
class SdtvConfirmIntent extends Intent {
  const SdtvConfirmIntent();
}

class SdtvBackIntent extends Intent {
  const SdtvBackIntent();
}

class SdtvMenuIntent extends Intent {
  const SdtvMenuIntent();
}

/// View / Select (keyboard: V). The menu unless the page gives it a job.
class SdtvViewIntent extends Intent {
  const SdtvViewIntent();
}

class SdtvPageUpIntent extends Intent {
  const SdtvPageUpIntent();
}

class SdtvPageDownIntent extends Intent {
  const SdtvPageDownIntent();
}

class SdtvChannelUpIntent extends Intent {
  const SdtvChannelUpIntent();
}

class SdtvChannelDownIntent extends Intent {
  const SdtvChannelDownIntent();
}

class SdtvPlayPauseIntent extends Intent {
  const SdtvPlayPauseIntent();
}

/// Star / unstar focused channel (Y / F).
class SdtvFavoriteIntent extends Intent {
  const SdtvFavoriteIntent();
}

/// Mute / unmute (X / M) — mainly while watching.
class SdtvMuteIntent extends Intent {
  const SdtvMuteIntent();
}

/// Open guide search (/, Ctrl+F).
class SdtvSearchIntent extends Intent {
  const SdtvSearchIntent();
}
