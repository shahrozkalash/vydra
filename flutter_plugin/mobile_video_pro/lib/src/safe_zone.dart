class NormalizedRect {
  const NormalizedRect(this.left, this.top, this.right, this.bottom);
  final double left, top, right, bottom;
  double get width => right - left;
  double get height => bottom - top;
  bool contains(double x, double y) =>
      x >= left && x <= right && y >= top && y <= bottom;
}

class SafeZone {
  SafeZone._();

  /// Conservative editable-content guide, not an official platform guarantee.
  static const conservative = NormalizedRect(0.10, 0.12, 0.90, 0.82);

  /// A second, tighter guide for important text and logos.
  static const textSafe = NormalizedRect(0.12, 0.16, 0.88, 0.78);

  static NormalizedRect forAspectRatio(double aspectRatio) {
    if (aspectRatio <= 0) throw ArgumentError.value(aspectRatio, 'aspectRatio');
    // Keep a conservative inset. Apps should allow per-platform custom guides.
    return aspectRatio < 1 ? textSafe : conservative;
  }

  static bool isPointTextSafe(double x, double y, {NormalizedRect? zone}) =>
      (zone ?? textSafe).contains(x, y);
}
