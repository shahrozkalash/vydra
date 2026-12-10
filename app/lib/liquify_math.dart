import 'dart:math' as math;

import 'photo_layers.dart';

/// Liquify / Forward Warp maths (+89) — the Dart twin of the
/// native photo compositor's per-pixel pass and of
/// tools/warp_tools.py `liquify_warp`.
///
/// A stroke is a brush (radius as a fraction of canvas width,
/// strength 0..1) plus flat samples [x, y, dx, dy, ...] in
/// canvas fractions (x/dx of width, y/dy of height; (x, y) is
/// the brush centre, (dx, dy) the movement that brought it
/// there). The displacement field D on SOURCE pixels is built
/// compositionally: each sample subdivides into substeps of
/// at most radius/16, and a source point p currently sitting
/// at q = p + D(p) gains strength * falloff(|q - c| / radius)
/// * d from a substep at centre c with movement d — pushed
/// points keep travelling with the brush. falloff is a
/// truncated renormalised Gaussian, exactly 0 at and beyond
/// the brush radius, so far-field pixels are byte-identical.
/// The radius/16 substep clamp is the fold guard: one
/// substep's Jacobian spectral norm is at most
/// max|falloff'| / 16 ~= 0.115 < 1, so every substep (and
/// their composition) is orientation-preserving — no tearing
/// however extreme the drag. Rendering inverts p + D(p) = q
/// with a damped iteration (native pass).
///
/// The native Kotlin pass renders preview and export; this
/// twin exists so the field maths is cross-checkable against
/// the Python engine on sampled points, and so the stage can
/// reason about brush geometry in the same units.

/// Truncated renormalised Gaussian brush falloff.
/// t = distance / radius; falloff(0) = 1, falloff(1) = 0.
double liquifyFalloff(double t) {
  if (t >= 1.0) return 0.0;
  const double edge = 0.011108996538242306; // exp(-4.5)
  final double w =
      (math.exp(-4.5 * t * t) - edge) / (1.0 - edge);
  return w < 0.0 ? 0.0 : w;
}

/// Displacement (in pixels) at source pixel ([px], [py]) of a
/// [width] x [height] canvas under [strokes], simulating the
/// compositional accumulation for that one point. Identical
/// arithmetic to the Python engine's field at that pixel and
/// to the native pass's field build.
List<double> liquifyFieldAt(
  double px,
  double py,
  double width,
  double height,
  List<LiquifyStroke> strokes,
) {
  double dispX = 0.0;
  double dispY = 0.0;
  for (final LiquifyStroke stroke in strokes) {
    final double radius = stroke.radiusFrac * width;
    if (radius <= 0 || stroke.strength == 0) continue;
    final List<double> s = stroke.samples;
    for (int i = 0; i + 3 < s.length; i += 4) {
      final double cx = s[i] * width;
      final double cy = s[i + 1] * height;
      final double dx = s[i + 2] * width;
      final double dy = s[i + 3] * height;
      final double dist = math.sqrt(dx * dx + dy * dy);
      if (dist == 0) continue;
      final int n =
          math.max(1, (dist / (radius / 16.0)).ceil());
      for (int k = 0; k < n; k++) {
        final double f = (k + 1) / n;
        final double subCx = cx - dx + dx * f;
        final double subCy = cy - dy + dy * f;
        final double qx = px + dispX;
        final double qy = py + dispY;
        final double ddx = qx - subCx;
        final double ddy = qy - subCy;
        final double d = math.sqrt(ddx * ddx + ddy * ddy);
        final double wgt =
            stroke.strength * liquifyFalloff(d / radius);
        if (wgt == 0) continue;
        dispX += wgt * dx / n;
        dispY += wgt * dy / n;
      }
    }
  }
  return <double>[dispX, dispY];
}
