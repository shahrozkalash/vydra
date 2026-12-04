import 'dart:math' as math;

import 'package:mobile_video_pro/mobile_video_pro.dart';

import 'project.dart';

/// The grade LUT's cube side length. 17³ = 4,913 lattice points:
/// small enough to generate instantly and to cross the method
/// channel as a plain int list, fine enough that trilinear
/// sampling (native preview) and the GPU's own LUT sampling
/// (Media3 SingleColorLut) stay visually smooth for the gentle
/// curves these twelve parameters produce.
const int kGradeLutSize = 17;

/// Builds the 3D LUT for [grade] as a flat list of packed ARGB
/// ints in R-major order — index = (r × N + g) × N + b, each
/// entry the OUTPUT colour for that lattice input colour. This
/// is the exact transport the plugin's ExportConfig and its
/// still-grading call both consume.
///
/// The per-colour math mirrors the Python toolbox's
/// color_grade.py pipeline (the semantic reference), restricted
/// to the twelve point operations — every stage is a pure
/// function of the input colour, which is what makes it
/// LUT-expressible:
///
///   exposure → temperature/tint gains → contrast →
///   highlights/shadows (luma-masked) → brilliance (luma-ratio)
///   → whites/blacks points → vibrance → saturation → fade
///
/// Slider mapping: exposure −100..+100 = −2..+2 stops; contrast
/// and saturation are multipliers 1 + v/100; the rest are v/100
/// in the toolbox's own units (highlights/shadows ±0.30 of
/// range, fade lift 0.18, vibrance up to +85% on unsaturated
/// colours, temperature/tint gains ±0.18/±0.12 per channel).
List<int> buildGradeLut(GradeSettings grade) {
  const int n = kGradeLutSize;
  final List<int> cube = List<int>.filled(n * n * n, 0);
  int index = 0;
  for (int ri = 0; ri < n; ri++) {
    for (int gi = 0; gi < n; gi++) {
      for (int bi = 0; bi < n; bi++) {
        final (double r, double g, double b) = _gradeColour(
          ri / (n - 1),
          gi / (n - 1),
          bi / (n - 1),
          grade,
        );
        cube[index++] = 0xFF000000 |
            ((r * 255).round() << 16) |
            ((g * 255).round() << 8) |
            (b * 255).round();
      }
    }
  }
  return cube;
}

double _clamp01(double v) => v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);

double _luma(double r, double g, double b) =>
    0.2126 * r + 0.7152 * g + 0.0722 * b;

/// One colour through the grade pipeline, in 0..1 space. Stages
/// clip where the toolbox clips, so the LUT tracks its intent
/// stage by stage.
(double, double, double) _gradeColour(
  double r,
  double g,
  double b,
  GradeSettings grade,
) {
  // 1. Exposure: a plain gain of 2^stops.
  if (grade.exposure != 0) {
    final double gain = math.pow(2.0, grade.exposure / 50.0).toDouble();
    r = _clamp01(r * gain);
    g = _clamp01(g * gain);
    b = _clamp01(b * gain);
  }
  // 2. Temperature / tint: per-channel gains (warm pushes red
  // up and blue down; tint pushes magenta against green).
  if (grade.temperature != 0 || grade.tint != 0) {
    final double t = grade.temperature / 100.0;
    final double ti = grade.tint / 100.0;
    r = _clamp01(r * (1.0 + 0.18 * t + 0.06 * ti));
    g = _clamp01(g * (1.0 - 0.12 * ti));
    b = _clamp01(b * (1.0 - 0.18 * t + 0.06 * ti));
  }
  // 3. Contrast around mid-grey.
  if (grade.contrast != 0) {
    final double m = 1.0 + grade.contrast / 100.0;
    r = _clamp01((r - 0.5) * m + 0.5);
    g = _clamp01((g - 0.5) * m + 0.5);
    b = _clamp01((b - 0.5) * m + 0.5);
  }
  // 4. Highlights / shadows: a luma-masked lift applied equally
  // to all channels, so hue survives.
  if (grade.highlights != 0 || grade.shadows != 0) {
    final double l = _luma(r, g, b);
    final double hi = math
        .pow(_clamp01((l - 0.5) * 2.0), 1.5)
        .toDouble();
    final double sh = math
        .pow(_clamp01((0.5 - l) * 2.0), 1.5)
        .toDouble();
    final double delta = (grade.highlights / 100.0) * 0.30 * hi +
        (grade.shadows / 100.0) * 0.30 * sh;
    r = _clamp01(r + delta);
    g = _clamp01(g + delta);
    b = _clamp01(b + delta);
  }
  // 5. Brilliance: lift the shadows, tame the highlights and
  // add a midtone S — applied as a luma-ratio scale so hue and
  // saturation ride along.
  if (grade.brilliance != 0) {
    final double a = grade.brilliance / 100.0;
    final double l = _luma(r, g, b);
    final double hi = math
        .pow(_clamp01((l - 0.5) * 2.0), 1.5)
        .toDouble();
    final double sh = math
        .pow(_clamp01((0.5 - l) * 2.0), 1.5)
        .toDouble();
    final double mid = 4.0 * l * (1.0 - l);
    final double deltaL =
        a * 0.35 * sh - a * 0.15 * hi + a * 0.12 * (l - 0.5) * mid;
    final double newL = _clamp01(l + deltaL);
    if (l > 1e-5) {
      final double scale = newL / l;
      r = _clamp01(r * scale);
      g = _clamp01(g * scale);
      b = _clamp01(b * scale);
    } else {
      r = _clamp01(r + deltaL);
      g = _clamp01(g + deltaL);
      b = _clamp01(b + deltaL);
    }
  }
  // 6. Whites / blacks: black- and white-point remap.
  if (grade.whites != 0 || grade.blacks != 0) {
    final double blackPt = -0.15 * (grade.blacks / 100.0);
    final double whitePt = 1.0 - 0.18 * (grade.whites / 100.0);
    final double span = math.max(whitePt - blackPt, 0.05);
    r = _clamp01((r - blackPt) / span);
    g = _clamp01((g - blackPt) / span);
    b = _clamp01((b - blackPt) / span);
  }
  // 7. Vibrance (saturation-selective) then plain saturation.
  if (grade.vibrance != 0) {
    final double l = _luma(r, g, b);
    final double curSat =
        math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
    final double scale =
        1.0 + (grade.vibrance / 100.0) * 0.85 * (1.0 - curSat);
    r = _clamp01(l + (r - l) * scale);
    g = _clamp01(l + (g - l) * scale);
    b = _clamp01(l + (b - l) * scale);
  }
  if (grade.saturation != 0) {
    final double l = _luma(r, g, b);
    final double m = 1.0 + grade.saturation / 100.0;
    r = _clamp01(l + (r - l) * m);
    g = _clamp01(l + (g - l) * m);
    b = _clamp01(l + (b - l) * m);
  }
  // 8. Fade: lift the blacks toward grey and pull the whites
  // down a touch — the matte-film look. (The toolbox applies
  // fade for positive amounts; the same remap extends
  // symmetrically to negative values, deepening the blacks.)
  if (grade.fade != 0) {
    final double a = grade.fade / 100.0;
    final double lift = 0.18 * a;
    final double white = 1.0 - 0.07 * a;
    r = _clamp01(lift + r * (white - lift));
    g = _clamp01(lift + g * (white - lift));
    b = _clamp01(lift + b * (white - lift));
  }
  return (r, g, b);
}

/// The Auto Grade heuristic: colour statistics of one frame in,
/// a starting [GradeSettings] out. Mirrors the toolbox's
/// histogram-based `suggest_auto_grade` (it is a heuristic, not
/// an AI model): aim the median luma at a healthy mid, set the
/// black/white points from the 5th/95th percentiles when they
/// sit off the ends, add contrast when the percentile spread is
/// narrow, neutralise the channel-mean cast, and add a little
/// vibrance to dull frames.
GradeSettings autoGradeFromAnalysis(FrameAnalysis a) {
  double clampSlider(double v) =>
      v < -100.0 ? -100.0 : (v > 100.0 ? 100.0 : v);
  double clampUnit(double v, double lo, double hi) =>
      v < lo ? lo : (v > hi ? hi : v);

  // Exposure: stops to bring the median luma toward 0.45,
  // damped so an already-dark scene is not blown out.
  int exposure = 0;
  if (a.medianLuma > 1e-4) {
    final double stops = clampUnit(
      0.85 * (math.log(0.45 / a.medianLuma) / math.ln2),
      -2.0,
      2.0,
    );
    exposure = (stops * 50).round();
  }
  // Blacks: if the 5th percentile floats above true black,
  // deepen; whites mirrored at the top end.
  final int blacks = a.p5Luma > 0.04
      ? (clampUnit((0.02 - a.p5Luma) * 3.0, -0.6, 0.6) * 100).round()
      : 0;
  final int whites = a.p95Luma < 0.90
      ? (clampUnit((a.p95Luma - 0.94) * 3.0, -0.6, 0.6) * 100).round()
      : 0;
  // Contrast: a narrow percentile spread gets opened up.
  final double spread = a.p95Luma - a.p5Luma;
  final int contrast =
      (math.max(0.0, 0.62 - spread) * 0.55 * 100).round();
  // White balance: counter the cast between the channel means.
  final int temperature =
      (clampUnit((a.meanB - a.meanR) * 1.5, -0.6, 0.6) * 100).round();
  final int tint = (clampUnit(
        (a.meanG - 0.5 * (a.meanR + a.meanB)) * 1.5,
        -0.6,
        0.6,
      ) *
      100)
      .round();
  final int vibrance = a.meanSaturation < 0.22 ? 30 : 0;
  return GradeSettings(
    exposure: clampSlider(exposure.toDouble()).round(),
    contrast: clampSlider(contrast.toDouble()).round(),
    whites: whites,
    blacks: blacks,
    saturation: 0,
    vibrance: vibrance,
    temperature: temperature,
    tint: tint,
  );
}
