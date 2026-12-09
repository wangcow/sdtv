/// Settings → Player → Recent channels: how the live overlay shows the
/// channels watched lately.
enum RecentChannelsStyle {
  /// A Recent button on the overlay opens the strip (smaller overlay).
  button('Recent button'),

  /// The strip sits above the buttons whenever the overlay is up. Default.
  always('Always shown');

  const RecentChannelsStyle(this.label);

  final String label;

  RecentChannelsStyle get next => values[(index + 1) % values.length];
}

/// Settings → Player → Previous channel button: the pad button that flips
/// back to the channel watched before this one, while watching live.
enum LastChannelButton {
  /// View (left of the Deck's screen; otherwise a second ☰).
  view('View'),

  /// Y, the default. Y never stars while watching anyway (too easy to hit
  /// by mistake); the overlay's Favorite button does.
  y('Y'),

  /// X (then mute is in the ☰ watch menu only).
  x('X');

  const LastChannelButton(this.label);

  final String label;

  LastChannelButton step(int delta) =>
      values[((index + delta) % values.length + values.length) % values.length];
}
