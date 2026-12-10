import 'dart:math' as math;
import 'dart:typed_data';

/// Auto-Blend (+88) maths — the Dart twin of the native photo
/// compositor's per-pixel pass and of tools/blend_tools.py.
///
/// A pasted layer (donor face / lips) over a base photo: the
/// seam is hidden by a DISTANCE-feathered alpha (the mask's
/// signed distance field drives a smoothstep ramp across
/// +/- feather px, so the transition band follows the mask
/// shape), and the tone is harmonised by a boundary-anchored
/// low-frequency correction field: in a ring around the
/// boundary, base and source are both known, so their
/// difference there is the tone error; that difference is
/// spread smoothly over the region by normalized convolution
/// (Gaussian-weighted average of the ring samples, multi-
/// scale) and added to the source, gated by the feather ramp.
/// At the boundary the corrected source meets the base; inside,
/// the correction is smooth, so the source's own detail and
/// shading gradients survive.
///
/// Selection modify (contract / expand / feather) is the same
/// signed distance field: shift > 0 expands, shift < 0
/// contracts, feather softens the moved boundary. This file
/// implements the mask-side maths in Dart because the painted
/// mask is rasterized here; the native Kotlin pass implements
/// the identical spec for the layer composite, so preview and
/// export agree.
///
/// The mask boundary is coverage > peak/2, so a selection
/// painted at reduced strength still has a shape to modify,
/// and a binary mask thresholds at 0.5 exactly. Semi-
/// transparent coverage away from the boundary is preserved:
/// out = clamp(mask + peak * (g - shape), 0, peak).

double blendSmoothstep(double t) {
  final double c = t.clamp(0.0, 1.0).toDouble();
  return c * c * (3.0 - 2.0 * c);
}

/// Chamfer distance (px) from every pixel to the nearest
/// false pixel of [binary] (0 on false pixels). Two-pass
/// 1/sqrt(2) chamfer, same neighbour order as the Python and
/// Kotlin twins.
Float64List _chamferDt(List<bool> binary, int w, int h) {
  const double inf = 1e9;
  final double diag = math.sqrt(2.0);
  final Float64List d = Float64List(w * h);
  for (int i = 0; i < w * h; i++) {
    d[i] = binary[i] ? inf : 0.0;
  }
  // Forward pass: (-1,-1) (-1,0) (-1,+1) (0,-1).
  for (int y = 0; y < h; y++) {
    final int row = y * w;
    for (int x = 0; x < w; x++) {
      double best = d[row + x];
      if (y > 0) {
        final int up = row - w + x;
        best = math.min(best, d[up] + 1.0);
        if (x > 0) best = math.min(best, d[up - 1] + diag);
        if (x < w - 1) best = math.min(best, d[up + 1] + diag);
      }
      if (x > 0) best = math.min(best, d[row + x - 1] + 1.0);
      d[row + x] = best;
    }
  }
  // Backward pass: (+1,+1) (+1,0) (+1,-1) (0,+1).
  for (int y = h - 1; y >= 0; y--) {
    final int row = y * w;
    for (int x = w - 1; x >= 0; x--) {
      double best = d[row + x];
      if (y < h - 1) {
        final int down = row + w + x;
        best = math.min(best, d[down] + 1.0);
        if (x > 0) best = math.min(best, d[down - 1] + diag);
        if (x < w - 1) best = math.min(best, d[down + 1] + diag);
      }
      if (x < w - 1) best = math.min(best, d[row + x + 1] + 1.0);
      d[row + x] = best;
    }
  }
  return d;
}

/// Signed distance (px) to the mask boundary: positive inside,
/// negative outside, 0 at the boundary (a boundary pixel
/// centre sits at +/-0.5). The image edge counts as outside,
/// so a full-canvas selection contracts from the frame edge.
Float64List blendSignedDistance(List<double> mask, int w, int h) {
  double peak = 0.0;
  for (final double v in mask) {
    if (v > peak) peak = v;
  }
  final double threshold = peak > 0.0 ? 0.5 * peak : 0.5;
  // Pad with false so the frame edge is a boundary.
  final int pw = w + 2;
  final int ph = h + 2;
  final List<bool> shape =
      List<bool>.filled(pw * ph, false);
  final List<bool> inverse =
      List<bool>.filled(pw * ph, true);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final bool inside = mask[y * w + x] > threshold;
      shape[(y + 1) * pw + x + 1] = inside;
      inverse[(y + 1) * pw + x + 1] = !inside;
    }
  }
  final Float64List inside = _chamferDt(shape, pw, ph);
  final Float64List outside = _chamferDt(inverse, pw, ph);
  final Float64List out = Float64List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int pi = (y + 1) * pw + x + 1;
      out[y * w + x] = shape[pi]
          ? inside[pi] - 0.5
          : -(outside[pi] - 0.5);
    }
  }
  return out;
}

/// Contract (shiftPx < 0) / expand (shiftPx > 0) a selection
/// mask by |shift| px, softening the moved boundary over
/// +/- featherPx. Identity at 0/0.
Float64List blendModifyMask(
  List<double> mask,
  int w,
  int h, {
  double shiftPx = 0.0,
  double featherPx = 0.0,
}) {
  final Float64List m = Float64List(w * h);
  double peak = 0.0;
  for (int i = 0; i < w * h; i++) {
    m[i] = mask[i].clamp(0.0, 1.0).toDouble();
    if (m[i] > peak) peak = m[i];
  }
  if (peak <= 0.0 || (shiftPx == 0.0 && featherPx <= 0.0)) {
    return m;
  }
  final Float64List d = blendSignedDistance(m, w, h);
  final double threshold = -shiftPx;
  final Float64List out = Float64List(w * h);
  for (int i = 0; i < w * h; i++) {
    final double g = featherPx > 0.0
        ? blendSmoothstep(
            (d[i] - (threshold - featherPx)) / (2.0 * featherPx))
        : (d[i] > threshold ? 1.0 : 0.0);
    final double shape = m[i] > 0.5 * peak ? 1.0 : 0.0;
    out[i] = (m[i] + peak * (g - shape)).clamp(0.0, peak).toDouble();
  }
  return out;
}

/// The Auto-Blend feather gate at signed distance [d]:
/// smoothstep across [-featherPx, +featherPx]. Exactly 0
/// outside the band, 1 deep inside — the tone correction is
/// gated by this too, so nothing changes outside the band.
double blendFeatherGate(double d, double featherPx) {
  if (featherPx <= 0.0) return d > 0.0 ? 1.0 : 0.0;
  return blendSmoothstep((d + featherPx) / (2.0 * featherPx));
}

/// Distance-feathered coverage (the alpha Auto-Blend
/// composites with, before layer opacity): strength blends
/// between the original coverage and the feathered one;
/// strength 0 is the identity.
Float64List blendFeatherCoverage(
  List<double> mask,
  int w,
  int h, {
  required double featherPx,
  double strength = 1.0,
}) {
  final Float64List m = Float64List(w * h);
  double peak = 0.0;
  for (int i = 0; i < w * h; i++) {
    m[i] = mask[i].clamp(0.0, 1.0).toDouble();
    if (m[i] > peak) peak = m[i];
  }
  if (peak <= 0.0 || strength <= 0.0 || featherPx <= 0.0) {
    return m;
  }
  final Float64List d = blendSignedDistance(m, w, h);
  final Float64List out = Float64List(w * h);
  for (int i = 0; i < w * h; i++) {
    final double g = blendFeatherGate(d[i], featherPx);
    final double shape = m[i] > 0.5 * peak ? 1.0 : 0.0;
    out[i] = (m[i] + strength * peak * (g - shape))
        .clamp(0.0, peak)
        .toDouble();
  }
  return out;
}
