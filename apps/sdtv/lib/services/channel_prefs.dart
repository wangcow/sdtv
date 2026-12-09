/// Settings → Player → Recent channels: how the live overlay shows the
/// channels watched lately.
enum RecentChannelsStyle {
  /// A Recent button on the overlay opens the strip (lighter overlay).
  button('Recent button'),

  /// The strip sits above the buttons whenever the overlay is up.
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

  /// Y (then starring is on the overlay's Favorite button only).
  y('Y'),

  /// X (then mute is in the ☰ watch menu only).
  x('X');

  const LastChannelButton(this.label);

  final String label;

  LastChannelButton step(int delta) =>
      values[((index + delta) % values.length + values.length) % values.length];
}
