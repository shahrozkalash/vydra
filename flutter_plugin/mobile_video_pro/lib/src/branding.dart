class WatermarkConfig {
  const WatermarkConfig({
    required this.assetPath,
    this.x = 0.88,
    this.y = 0.92,
    this.widthFraction = 0.12,
    this.opacity = 0.8,
    this.start = Duration.zero,
    this.end,
    this.marginFraction = 0.03,
  }) : assert(x >= 0 && x <= 1),
       assert(y >= 0 && y <= 1),
       assert(widthFraction > 0 && widthFraction <= 1),
       assert(opacity >= 0 && opacity <= 1);

  final String assetPath;
  /// Anchor point normalized to output dimensions.
  final double x, y;
  final double widthFraction, opacity, marginFraction;
  final Duration start;
  final Duration? end;

  Map<String, Object?> toMap() => {
    'assetPath': assetPath, 'x': x, 'y': y,
    'widthFraction': widthFraction, 'opacity': opacity,
    'startMs': start.inMilliseconds, 'endMs': end?.inMilliseconds,
    'marginFraction': marginFraction,
  };
}
