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
///   → whites/blacks points → vibrance → saturation →
///   HSL mixer → colour wheels (luma-band tints) → fade
///
/// Slider mapping: exposure −100..+100 = −2..+2 stops; contrast
/// and saturation are multipliers 1 + v/100; the rest are v/100
/// in the toolbox's own units (highlights/shadows ±0.30 of
/// range, fade lift 0.18, vibrance up to +85% on unsaturated
/// colours, temperature/tint gains ±0.18/±0.12 per channel).
///
/// Grade round 2 adds two more LUT stages, again mirroring
/// color_grade.py: the TONE CURVES (the toolbox's tone_curve /
/// channel_curves — here bounded to a 3-point form: each
/// channel's shadows/midtones/highlights sliders bend a smooth
/// monotone curve through five control points, endpoints
/// near-fixed, exactly the shape a 3-slider curve UI can
/// honestly offer) run after whites/blacks, and the HSL MIXER
/// (the toolbox's _apply_hsl_mixer, Gaussian hue weights with
/// sigma 18°, chroma-gated so neutrals never move) runs after
/// saturation. The spatial fields of [GradeSettings] are NOT
/// here — a LUT cannot express them; they live in the native
/// grade pass (see project.dart).
List<int> buildGradeLut(GradeSettings grade) {
  return buildLayeredGradeLut(
    <GradeLayer>[GradeLayer(settings: grade)],
  );
}

/// One colour through ONE grade layer (R3 fix round): the
/// layer's full pipeline, blended toward the layer's input
/// by its strength — strength 100 is the pipeline itself,
/// strength 0 (or a disabled layer, or neutral settings)
/// passes the colour through untouched.
(double, double, double) _gradeColourLayered(
  double r,
  double g,
  double b,
  GradeLayer layer,
) {
  if (!layer.enabled || layer.strength <= 0 || layer.settings.isNeutral) {
    return (r, g, b);
  }
  final (double gr, double gg, double gb) =
      _gradeColour(r, g, b, layer.settings);
  if (layer.strength >= 100) return (gr, gg, gb);
  final double t = layer.strength / 100.0;
  return (
    r + (gr - r) * t,
    g + (gg - g) * t,
    b + (gb - b) * t,
  );
}

/// Builds the 3D LUT for a grade STACK (R3 fix round): every
/// lattice colour runs through [layers] IN ORDER — layer 1's
/// transform first, then layer 2's at its strength, and so
/// on — followed by [clipLayers] (a clip's own stack, e.g. a
/// Smart Continuity correction) the same way. The result is
/// the single cube the native side already consumes: layering
/// is entirely a Dart-side composition, no native change.
/// Composition is exact, not a parameter merge, so stacked
/// grades interact exactly as sequential renders would.
List<int> buildLayeredGradeLut(
  List<GradeLayer> layers, {
  List<GradeLayer> clipLayers = const <GradeLayer>[],
}) {
  const int n = kGradeLutSize;
  final List<int> cube = List<int>.filled(n * n * n, 0);
  int index = 0;
  for (int ri = 0; ri < n; ri++) {
    for (int gi = 0; gi < n; gi++) {
      for (int bi = 0; bi < n; bi++) {
        double r = ri / (n - 1);
        double g = gi / (n - 1);
        double b = bi / (n - 1);
        for (final GradeLayer layer in layers) {
          (r, g, b) = _gradeColourLayered(r, g, b, layer);
        }
        for (final GradeLayer layer in clipLayers) {
          (r, g, b) = _gradeColourLayered(r, g, b, layer);
        }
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

/// Zero checks for the Color Tools lists, kept here because
/// the LUT builder is their main consumer.
extension GradeColorTools on GradeSettings {
  bool get _hslAllZero {
    for (int b = 0; b < 8; b++) {
      for (int c = 0; c < 3; c++) {
        if (hslAt(b, c) != 0) return false;
      }
    }
    return true;
  }

  bool get _curvesAllZero {
    for (int ch = 0; ch < 4; ch++) {
      for (int pt = 0; pt < 3; pt++) {
        if (curveAt(ch, pt) != 0) return false;
      }
    }
    return true;
  }

  bool get _wheelsAllZero {
    for (int b = 0; b < 3; b++) {
      for (int c = 0; c < 3; c++) {
        if (wheelAt(b, c) != 0) return false;
      }
    }
    return true;
  }
}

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
  // 6b. Tone curves (Color Tools): master curve on every
  // channel, then each channel's own curve. Bounded 3-point
  // form of the toolbox's spline curves — see _applyCurve.
  if (!grade._curvesAllZero) {
    r = _applyCurve(r, grade, 0);
    g = _applyCurve(g, grade, 0);
    b = _applyCurve(b, grade, 0);
    r = _applyCurve(r, grade, 1);
    g = _applyCurve(g, grade, 2);
    b = _applyCurve(b, grade, 3);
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
  // 7b. HSL mixer (Color Tools): the toolbox's 8-band mixer —
  // Gaussian hue weights (sigma 18 degrees), gated by chroma so
  // neutral pixels never move; hue shifts up to ±30 degrees,
  // luminance up to ±0.35, saturation in the toolbox's own
  // asymmetric form. See _applyHslMixer.
  if (!grade._hslAllZero) {
    final (double hr, double hg, double hb) = _applyHslMixer(r, g, b, grade);
    r = hr;
    g = hg;
    b = hb;
  }
  // 7c. Colour wheels (glow-up round): a faithful port of
  // color_grade.py's _apply_color_wheels in its v3 form —
  // each band's [r, g, b] tint is weighted by its luma band
  // (shadows (1−L)², midtones 4L(1−L), highlights L²) and
  // added at 0.25 strength, then clipped. Same chain
  // position as the toolbox: after the HSL mixer, before
  // fade. Cross-checked against the toolbox function on a
  // colour grid (max abs diff ~1e-7, float32 noise).
  if (!grade._wheelsAllZero) {
    final double l = _luma(r, g, b);
    final double wSh = (1.0 - l) * (1.0 - l);
    final double wMid = 4.0 * l * (1.0 - l);
    final double wHi = l * l;
    r = _clamp01(r +
        0.25 *
            (wSh * grade.wheelAt(0, 0) +
                wMid * grade.wheelAt(1, 0) +
                wHi * grade.wheelAt(2, 0)));
    g = _clamp01(g +
        0.25 *
            (wSh * grade.wheelAt(0, 1) +
                wMid * grade.wheelAt(1, 1) +
                wHi * grade.wheelAt(2, 1)));
    b = _clamp01(b +
        0.25 *
            (wSh * grade.wheelAt(0, 2) +
                wMid * grade.wheelAt(1, 2) +
                wHi * grade.wheelAt(2, 2)));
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

/// One channel value through one 3-point tone curve. The
/// curve is defined by five control points whose y values the
/// shadows/midtones/highlights sliders bend: x = 0, .25, .5,
/// .75, 1 with bends 0.15·s, 0.20·s, 0.20·m, 0.20·h, 0.15·h
/// (sliders in −1..1 units) — endpoints stay near the identity
/// so a curve cannot invert the range. Points are clamped
/// monotone (each y at least the previous), and interpolation
/// between points is smoothstep, a bounded stand-in for the
/// toolbox's monotone cubic (PCHIP) spline: same control-point
/// semantics, cheaper closed form.
double _applyCurve(double v, GradeSettings grade, int channel) {
  final double sh = grade.curveAt(channel, 0) / 100.0;
  final double mid = grade.curveAt(channel, 1) / 100.0;
  final double hi = grade.curveAt(channel, 2) / 100.0;
  if (sh == 0 && mid == 0 && hi == 0) return v;
  final List<double> ys = <double>[
    _clamp01(0.15 * sh),
    _clamp01(0.25 + 0.20 * sh),
    _clamp01(0.50 + 0.20 * mid),
    _clamp01(0.75 + 0.20 * hi),
    _clamp01(1.0 + 0.15 * hi),
  ];
  for (int i = 1; i < ys.length; i++) {
    if (ys[i] < ys[i - 1]) ys[i] = ys[i - 1];
  }
  final double x = _clamp01(v) * 4.0;
  final int seg = math.min(x.floor(), 3);
  final double t = x - seg;
  final double smooth = t * t * (3.0 - 2.0 * t);
  return _clamp01(ys[seg] + (ys[seg + 1] - ys[seg]) * smooth);
}

/// RGB (0..1) → HSL (h in degrees 0..360, s/l in 0..1) — the
/// same conversion the toolbox's _rgb_to_hsl_np performs.
(double, double, double) _rgbToHsl(double r, double g, double b) {
  final double cmax = math.max(r, math.max(g, b));
  final double cmin = math.min(r, math.min(g, b));
  final double delta = cmax - cmin;
  final double lum = 0.5 * (cmax + cmin);
  if (delta <= 1e-7) return (0.0, 0.0, lum);
  final double denom = 1.0 - (2.0 * lum - 1.0).abs();
  final double sat = _clamp01(delta / math.max(denom, 1e-7));
  double hue;
  if (cmax == r) {
    hue = 60.0 * (((g - b) / delta) % 6.0);
  } else if (cmax == g) {
    hue = 60.0 * (((b - r) / delta) + 2.0);
  } else {
    hue = 60.0 * (((r - g) / delta) + 4.0);
  }
  return (hue % 360.0, sat, lum);
}

/// HSL → RGB (0..1) — the toolbox's _hsl_to_rgb_np.
(double, double, double) _hslToRgb(double hue, double sat, double lum) {
  final double c = (1.0 - (2.0 * lum - 1.0).abs()) * sat;
  final double hp = (hue % 360.0) / 60.0;
  final double x = c * (1.0 - ((hp % 2.0) - 1.0).abs());
  final double m = lum - 0.5 * c;
  final int sector = hp.floor() % 6;
  double r = 0, g = 0, b = 0;
  switch (sector) {
    case 0:
      r = c;
      g = x;
    case 1:
      r = x;
      g = c;
    case 2:
      g = c;
      b = x;
    case 3:
      g = x;
      b = c;
    case 4:
      r = x;
      b = c;
    default:
      r = c;
      b = x;
  }
  return (_clamp01(r + m), _clamp01(g + m), _clamp01(b + m));
}

/// The toolbox's HSL band centre hues, matching
/// [kHslBandNames] order.
const List<double> _hslBandCentres = <double>[
  0, 30, 60, 120, 180, 240, 275, 315,
];

/// The HSL mixer stage: a faithful port of color_grade.py's
/// _apply_hsl_mixer. Each band contributes a Gaussian-weighted
/// (sigma 18°) hue/saturation/luminance delta, gated by chroma
/// (a ramp on saturation from 0.02 to 0.10) so neutrals — whose
/// hue is meaningless — never move.
(double, double, double) _applyHslMixer(
  double r,
  double g,
  double b,
  GradeSettings grade,
) {
  final (double hue, double sat, double lum) = _rgbToHsl(r, g, b);
  if (sat <= 1e-5) return (r, g, b);
  final double gate = _clamp01((sat - 0.02) / 0.08);
  double hueDelta = 0, satDelta = 0, lumDelta = 0;
  const double invTwoSigma2 = 1.0 / (2.0 * 18.0 * 18.0);
  for (int band = 0; band < 8; band++) {
    final double hs = grade.hslAt(band, 0) / 100.0;
    final double ss = grade.hslAt(band, 1) / 100.0;
    final double ls = grade.hslAt(band, 2) / 100.0;
    if (hs == 0 && ss == 0 && ls == 0) continue;
    double dist = (hue - _hslBandCentres[band] + 180.0) % 360.0 - 180.0;
    if (dist < -180.0) dist += 360.0;
    final double w =
        math.exp(-(dist * dist) * invTwoSigma2).toDouble() * gate;
    hueDelta += w * hs * 30.0;
    satDelta += w * ss;
    lumDelta += w * ls * 0.35;
  }
  final double newHue = (hue + hueDelta) % 360.0;
  final double satScale = satDelta >= 0 ? (1.0 - sat * 0.35) : sat;
  final double newSat = _clamp01(sat + satDelta * satScale);
  final double newLum = _clamp01(lum + lumDelta);
  return _hslToRgb(newHue, newSat, newLum);
}

/// Builds the COMPOSED LUT for one clip from two single
/// grades: the project grade applied first, then the clip's
/// own correction grade. Kept for the call sites that still
/// hold single grades (look thumbnails compose through the
/// layered builder directly); it is exactly
/// [buildLayeredGradeLut] with one layer on each side.
List<int> buildComposedGradeLut(
  GradeSettings projectGrade,
  GradeSettings clipGrade,
) {
  return buildLayeredGradeLut(
    <GradeLayer>[GradeLayer(settings: projectGrade)],
    clipLayers: <GradeLayer>[GradeLayer(settings: clipGrade)],
  );
}

/// The Smart Continuity correction for one clip, following
/// continuity_tools.py's semantics with the statistics
/// analyzeImage provides: match the clip's exposure (median
/// luma) and colour cast toward the REFERENCE clip (the first
/// V1 clip), never the other way round; the reference's own
/// correction is neutral.
///
/// The toolbox builds its correction from grey-world white
/// balance gains projected onto temperature/tint plus per
/// channel histogram-match curves. analyzeImage exposes channel
/// means instead of gains/histograms, so the projection here
/// uses the channel-mean RATIOS as the relative gains (the same
/// inversion the toolbox's _project_temperature_tint performs:
/// the R/B ratio sets temperature through r = 1 + 0.18t /
/// b = 1 − 0.18t, the green residual then sets tint through
/// g = 1 − 0.12ti), the median-luma ratio sets exposure, and
/// the percentile-spread ratio sets contrast in place of the
/// toolbox's curve-based tone alignment. Bounded adaptation,
/// stated plainly: same targets and same knob projection, from
/// summary statistics instead of full histograms.
GradeSettings continuityCorrectionGrade(
  FrameAnalysis reference,
  FrameAnalysis clip,
) {
  double clampSlider(double v) =>
      v < -100.0 ? -100.0 : (v > 100.0 ? 100.0 : v);
  int exposure = 0;
  if (clip.medianLuma > 1e-4 && reference.medianLuma > 1e-4) {
    final double stops =
        0.85 * (math.log(reference.medianLuma / clip.medianLuma) / math.ln2);
    exposure = clampSlider(stops * 50).round();
  }
  // Relative gains per channel (reference mean / clip mean),
  // overall scale divided out — exposure owns brightness.
  double relR = 1, relG = 1, relB = 1;
  if (clip.meanR > 1e-4 && clip.meanG > 1e-4 && clip.meanB > 1e-4) {
    relR = reference.meanR / clip.meanR;
    relG = reference.meanG / clip.meanG;
    relB = reference.meanB / clip.meanB;
    final double mean = (relR + relG + relB) / 3.0;
    if (mean > 1e-6) {
      relR /= mean;
      relG /= mean;
      relB /= mean;
    }
  }
  final double ratioRb = relR / math.max(relB, 1e-6);
  double temperature = (ratioRb - 1.0) / (0.18 * (ratioRb + 1.0));
  temperature = temperature.clamp(-1.0, 1.0).toDouble();
  final double predR = 1.0 + 0.18 * temperature;
  final double predB = 1.0 - 0.18 * temperature;
  final double common = 0.5 * (relR / predR + relB / predB);
  final double greenTarget = common > 1e-6 ? relG / common : 1.0;
  double tint = (1.0 - greenTarget) / 0.12;
  tint = tint.clamp(-1.0, 1.0).toDouble();
  final double refSpread = reference.p95Luma - reference.p5Luma;
  final double clipSpread = clip.p95Luma - clip.p5Luma;
  int contrast = 0;
  if (clipSpread > 0.05) {
    contrast =
        clampSlider((refSpread / clipSpread - 1.0) * 70).round();
  }
  return GradeSettings(
    exposure: exposure,
    contrast: contrast,
    temperature: clampSlider(temperature * 100).round(),
    tint: clampSlider(tint * 100).round(),
  );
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

/// One named Look in the Adjust panel's Looks row (glow-up
/// round): a real [GradeSettings] preset — nothing about it
/// is faked; the thumbnail is the playhead frame rendered
/// through this exact grade, and tapping applies this exact
/// grade as one undoable step. Only LUT-expressible fields
/// are used, so the thumbnail is precisely what applying
/// the look produces (spatial effects are not smuggled in).
class GradeLook {
  const GradeLook(this.id, this.name, this.grade);

  final String id;
  final String name;
  final GradeSettings grade;
}

/// The Looks row presets. "Original" is the neutral grade.
const List<GradeLook> kGradeLooks = <GradeLook>[
  GradeLook('original', 'Original', GradeSettings()),
  GradeLook(
    'cinematic',
    'Cinematic',
    GradeSettings(
      contrast: 18,
      saturation: -12,
      temperature: -6,
      highlights: -15,
      shadows: 8,
      blacks: -8,
      fade: 10,
      // Teal shadows, warm highlights — the film split-tone,
      // through the colour wheels.
      wheels: <double>[
        -0.10, 0.25, 0.35, // shadows
        0.0, 0.0, 0.0, // midtones
        0.30, 0.12, -0.15, // highlights
      ],
    ),
  ),
  GradeLook(
    'warm',
    'Warm',
    GradeSettings(
      temperature: 22,
      vibrance: 12,
      saturation: 6,
      highlights: -5,
      fade: 6,
    ),
  ),
  GradeLook(
    'cold',
    'Cold',
    GradeSettings(
      temperature: -24,
      tint: -4,
      saturation: -4,
      contrast: 8,
      exposure: 2,
    ),
  ),
  GradeLook(
    'vivid',
    'Vivid',
    GradeSettings(
      saturation: 32,
      vibrance: 20,
      contrast: 10,
      brilliance: 6,
    ),
  ),
  GradeLook(
    'fade',
    'Fade',
    GradeSettings(
      fade: 38,
      contrast: -14,
      blacks: 16,
      saturation: -10,
    ),
  ),
  GradeLook(
    'mono',
    'Mono',
    GradeSettings(
      saturation: -100,
      contrast: 12,
      brilliance: 8,
    ),
  ),
  GradeLook(
    'punch',
    'Punch',
    GradeSettings(
      contrast: 26,
      saturation: 10,
      vibrance: 10,
      blacks: -12,
      whites: 8,
    ),
  ),
  GradeLook(
    'soft',
    'Soft',
    GradeSettings(
      contrast: -8,
      fade: 14,
      saturation: -6,
      highlights: -12,
      brilliance: -10,
    ),
  ),
];
