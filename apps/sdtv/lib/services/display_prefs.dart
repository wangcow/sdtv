/// Settings → Display → Interface size.
///
/// No size above Standard: on a 1080p TV Standard is already laid out at
/// 1280×720, the smallest size the guide is built for.
enum UiSize {
  standard('Standard', 1.0),
  small('Small', 0.85);

  const UiSize(this.label, this.factor);

  final String label;
  final double factor;

  UiSize get next => values[(index + 1) % values.length];
}
