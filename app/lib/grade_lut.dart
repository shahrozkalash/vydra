import 'dart:math' as math;
import 'dart:typed_data';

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
/// colours).
///
/// The Color Studio fix rounds 1–5 (2026-12-09) are ported
/// here from the fixed Python engine: exposure is a
/// linear-light gain with a soft highlight shoulder (R1),
/// temperature/tint are luma-normalized ratio gains (R4),
/// contrast above 1 is a symmetric power S-curve and
/// whites/blacks are per-point endpoint stretches (R2),
/// vibrance attenuates its boost on skin tones via the
/// shared skin weight (R3 + R5), and the tone curves
/// interpolate with true Fritsch–Carlson monotone cubics
/// (R4). The rounds' spatial halves (noise reduction, the
/// shadow chroma guard) are NOT here — they live in the
/// native grade pass, like the other spatial fields.
///
/// Grade round 2 adds two more LUT stages, again mirroring
/// color_grade.py: the TONE CURVES (the toolbox's tone_curve /
/// channel_curves — here bounded to a 3-point form: each
/// channel's shadows/midtones/highlights sliders bend a smooth
/// monotone curve through five control points, endpoints
/// near-fixed, exactly the shape a 3-slider curve UI can
/// honestly offer) run after whites/blacks, and the HSL MIXER
/// (the toolbox's _apply_hsl_mixer, Gaussian hue weights with
/// partition-of-unity cosine weights, chroma-gated) runs after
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
  (double, double, double) graded =
      _gradeColour(r, g, b, layer.settings);
  // Qualifier (+85): the mask is computed from the colour
  // ENTERING this layer (the original, as color_grade.py
  // computes it from the original frame), the scoped
  // mini-grade applies to the base-graded colour, and the
  // two blend by the mask:
  //   out = mask*mini(base) + (1-mask)*base.
  // Matte blur is spatial and cannot bake into a LUT; this
  // bake renders the unblurred matte. The Photo Editor's
  // native compositor applies the same maths per-pixel WITH
  // blur (preview and export), so blur is exact there; the
  // LUT surfaces (video stills/export) show blur=0 behaviour.
  final QualifierSettings? q = layer.settings.qualifier;
  if (q != null && q.hasMiniEffect) {
    final double mask = rangeMaskWeight(r, g, b, q);
    if (mask > 0.0) {
      final (double mr, double mg, double mb) =
          applyQualifierMini(graded.$1, graded.$2, graded.$3, q);
      graded = (
        mask * mr + (1.0 - mask) * graded.$1,
        mask * mg + (1.0 - mask) * graded.$2,
        mask * mb + (1.0 - mask) * graded.$3,
      );
    }
  }
  final (double gr, double gg, double gb) = graded;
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

/// sRGB EOTF (piecewise, exact) — color_grade.py's
/// _srgb_to_linear.
double _srgbToLinear(double c) => c <= 0.04045
    ? c / 12.92
    : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

/// sRGB OETF (piecewise, exact) — color_grade.py's
/// _linear_to_srgb.
double _linearToSrgb(double lin) => lin <= 0.0031308
    ? 12.92 * lin
    : 1.055 * math.pow(math.max(lin, 0.0), 1.0 / 2.4).toDouble() -
        0.055;

/// The shared skin-tone weight (color_grade.py's
/// _compute_skin_mask gates, fix round 5): hue inside
/// 5..50° with a 15° feather, saturation ramping in over
/// [0.08, 0.23] and out over [0.75, 0.90] with a ceiling
/// taper multiplied in (full weight to S 0.65, zero at
/// S 0.90 — skin rarely exceeds 0.65, saturated orange
/// objects do), lightness ramping in over [0.05, 0.20] —
/// the deep-skin fix, the old [0.15, 0.30] ramp is exactly
/// where deep skin lost its weight — and out over
/// [0.83, 0.98]. A pure per-colour function of HSL, so it
/// is LUT-expressible.
double _skinWeight(double r, double g, double b) {
  final (double hue, double sat, double lum) = _rgbToHsl(r, g, b);
  final double hueW = _clamp01((hue - (5.0 - 15.0)) / 15.0) *
      _clamp01(((50.0 + 15.0) - hue) / 15.0);
  final double satW = _clamp01((sat - 0.08) / 0.15) *
      _clamp01((0.90 - sat) / 0.15) *
      _clamp01((0.90 - sat) / 0.25);
  final double lumW =
      _clamp01((lum - 0.05) / 0.15) * _clamp01((0.98 - lum) / 0.15);
  return hueW * satW * lumW;
}

/// One colour through the grade pipeline, in 0..1 space. Stages
/// clip where the toolbox clips, so the LUT tracks its intent
/// stage by stage.
(double, double, double) _gradeColour(
  double r,
  double g,
  double b,
  GradeSettings grade,
) {
  // 1. Exposure: linear-light gain (fix round 1, mirroring
  // color_grade.py v8): decode to linear light, multiply by
  // 2^stops, and for positive stops compress above a 0.70
  // linear knee through an exponential shoulder (width 0.30,
  // asymptote 1.0) so highlights roll off instead of
  // hard-clipping half the ramp, then re-encode.
  if (grade.exposure != 0) {
    final double stops = grade.exposure / 50.0;
    final double gain = math.pow(2.0, stops).toDouble();
    double expose(double c) {
      double lin = _srgbToLinear(c) * gain;
      if (stops > 0.0 && lin > 0.70) {
        lin = 0.70 + 0.30 * (1.0 - math.exp(-(lin - 0.70) / 0.30));
      }
      return _clamp01(_linearToSrgb(lin));
    }

    r = expose(r);
    g = expose(g);
    b = expose(b);
  }
  // 2. Temperature / tint: ratio gains (fix round 4,
  // color_grade.py v11) — exponential in the sliders
  // (temperature axis 0.22 R / 0.26 B, split along the
  // Planckian locus; tint keeps 0.06 / −0.12 / 0.06 in the
  // same log space), normalized by their Rec.709
  // luma-weighted mean, so a neutral keeps its luma exactly
  // and white balance stops being an exposure change.
  if (grade.temperature != 0 || grade.tint != 0) {
    final double t = grade.temperature / 100.0;
    final double ti = grade.tint / 100.0;
    final double gr = math.exp(0.22 * t + 0.06 * ti);
    final double gg = math.exp(-0.12 * ti);
    final double gb = math.exp(-0.26 * t + 0.06 * ti);
    final double norm = 0.2126 * gr + 0.7152 * gg + 0.0722 * gb;
    r = _clamp01(r * gr / norm);
    g = _clamp01(g * gg / norm);
    b = _clamp01(b * gb / norm);
  }
  // 3. Contrast around mid-grey. For c > 1 a symmetric power
  // S-curve about the 0.5 pivot (fix round 2, color_grade.py
  // v9): slope exactly c at the pivot, endpoints exact
  // (0→0, 1→1), slope falling to 0 at both ends — a filmic
  // toe/shoulder, so nothing hard-clips. For c ≤ 1 the
  // affine never clips (it pulls the endpoints inward) and
  // is kept unchanged; c = 1 is identity in both branches.
  if (grade.contrast != 0) {
    final double m = 1.0 + grade.contrast / 100.0;
    if (m > 1.0) {
      double curve(double x) => x < 0.5
          ? 0.5 * math.pow(2.0 * x, m).toDouble()
          : 1.0 - 0.5 * math.pow(2.0 * (1.0 - x), m).toDouble();
      r = _clamp01(curve(r));
      g = _clamp01(curve(g));
      b = _clamp01(curve(b));
    } else {
      r = _clamp01((r - 0.5) * m + 0.5);
      g = _clamp01((g - 0.5) * m + 0.5);
      b = _clamp01((b - 0.5) * m + 0.5);
    }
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
  // 6. Whites / blacks: per-point endpoint stretches (fix
  // round 2, color_grade.py v9). Each point keeps its old
  // mapping (black_pt = −0.15·blacks anchored at white 1;
  // white_pt = 1 − 0.18·whites anchored at black 0), but
  // each stretch is blended in with a luma-distance weight
  // — full near its own endpoint, fading to zero across the
  // opposite range (blacks: full below luma 0.20, zero
  // above 0.60; whites: zero below 0.45, full above 0.85;
  // smoothstep between) — and passes through an exponential
  // soft floor/shoulder (knee 0.10 / 0.90) so levels past
  // the moved endpoint compress instead of hard-clipping.
  // Blacks apply before whites, as in the toolbox.
  if (grade.whites != 0 || grade.blacks != 0) {
    final double l = _luma(r, g, b);
    if (grade.blacks != 0) {
      final double blackPt = -0.15 * (grade.blacks / 100.0);
      final double tb = _clamp01((l - 0.20) / 0.40);
      final double wb = 1.0 - tb * tb * (3.0 - 2.0 * tb);
      double stretchBlack(double x) {
        double s = (x - blackPt) / (1.0 - blackPt);
        if (s < 0.10) {
          s = 0.10 - 0.10 * (1.0 - math.exp(-(0.10 - s) / 0.10));
        }
        return x + wb * (s - x);
      }

      r = stretchBlack(r);
      g = stretchBlack(g);
      b = stretchBlack(b);
    }
    if (grade.whites != 0) {
      final double whitePt = 1.0 - 0.18 * (grade.whites / 100.0);
      final double tw = _clamp01((l - 0.45) / 0.40);
      final double ww = tw * tw * (3.0 - 2.0 * tw);
      double stretchWhite(double x) {
        double s = x / whitePt;
        if (s > 0.90) {
          s = 0.90 + 0.10 * (1.0 - math.exp(-(s - 0.90) / 0.10));
        }
        return x + ww * (s - x);
      }

      r = stretchWhite(r);
      g = stretchWhite(g);
      b = stretchWhite(b);
    }
    r = _clamp01(r);
    g = _clamp01(g);
    b = _clamp01(b);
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
  // The vibrance boost is attenuated on skin tones (fix
  // rounds 3 + 5, color_grade.py v10/v12): the boost — not
  // the resulting scale — is multiplied by
  // (1 − 0.65·skinWeight), so a full-weight skin pixel gets
  // 0.35× the boost of a non-skin hue at equal chroma,
  // feathered by the skin gates (no hard edges). Applies
  // symmetrically to negative vibrance, as in the toolbox.
  if (grade.vibrance != 0) {
    final double l = _luma(r, g, b);
    final double curSat =
        math.max(r, math.max(g, b)) - math.min(r, math.min(g, b));
    final double boost =
        (grade.vibrance / 100.0) * 0.85 * (1.0 - curSat);
    final double scale =
        1.0 + boost * (1.0 - 0.65 * _skinWeight(r, g, b));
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
  // Partition-of-unity cosine hue weights, gated by chroma so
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
/// between points is a true Fritsch–Carlson monotone cubic
/// (PCHIP) — the toolbox's _build_monotone_spline_lut slope
/// formulas evaluated directly on the five points (fix round
/// 4). The five points span [0, 1] by construction, so the
/// toolbox's end-slope extension beyond partial point sets
/// has no counterpart here; what ports is the interpolation
/// itself, replacing the old smoothstep stand-in.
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
  const List<double> xs = <double>[0.0, 0.25, 0.5, 0.75, 1.0];
  final int n = xs.length;
  final List<double> h = <double>[
    for (int k = 0; k < n - 1; k++) xs[k + 1] - xs[k],
  ];
  final List<double> delta = <double>[
    for (int k = 0; k < n - 1; k++) (ys[k + 1] - ys[k]) / h[k],
  ];
  final List<double> m = List<double>.filled(n, 0.0);
  // Interior slopes: weighted harmonic mean of the secant
  // slopes, zero at a local extremum (Fritsch–Carlson).
  for (int k = 1; k < n - 1; k++) {
    if (delta[k - 1] * delta[k] <= 0.0) {
      m[k] = 0.0;
    } else {
      final double w1 = 2.0 * h[k] + h[k - 1];
      final double w2 = h[k] + 2.0 * h[k - 1];
      m[k] = (w1 + w2) / (w1 / delta[k - 1] + w2 / delta[k]);
    }
  }
  // End slopes: the one-sided three-point estimate, zeroed
  // against the end secant's sign and capped at 3× it.
  double endSlope(double d0, double d1, double h0, double h1) {
    double s = ((2.0 * h0 + h1) * d0 - h0 * d1) / (h0 + h1);
    if (s * d0 <= 0.0) {
      s = 0.0;
    } else if (d0 * d1 < 0.0 && s.abs() > 3.0 * d0.abs()) {
      s = 3.0 * d0;
    }
    return s;
  }

  m[0] = endSlope(delta[0], delta[1], h[0], h[1]);
  m[n - 1] = endSlope(delta[n - 2], delta[n - 3], h[n - 2], h[n - 3]);
  // Monotonicity limiter: rescale any segment whose end
  // slopes overshoot the secant (alpha² + beta² > 9).
  for (int k = 0; k < n - 1; k++) {
    if (delta[k].abs() <= 1e-14) {
      m[k] = 0.0;
      m[k + 1] = 0.0;
    } else {
      final double alpha = m[k] / delta[k];
      final double beta = m[k + 1] / delta[k];
      final double sq = alpha * alpha + beta * beta;
      if (sq > 9.0) {
        final double tau = 3.0 / math.sqrt(sq);
        m[k] = tau * alpha * delta[k];
        m[k + 1] = tau * beta * delta[k];
      }
    }
  }
  final double x = _clamp01(v);
  final int seg = math.min((x / 0.25).floor(), n - 2);
  final double t = (x - xs[seg]) / h[seg];
  final double t2 = t * t;
  final double t3 = t2 * t;
  final double h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
  final double h10 = t3 - 2.0 * t2 + t;
  final double h01 = -2.0 * t3 + 3.0 * t2;
  final double h11 = t3 - t2;
  return _clamp01(h00 * ys[seg] +
      h10 * h[seg] * m[seg] +
      h01 * ys[seg + 1] +
      h11 * h[seg] * m[seg + 1]);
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
/// _apply_hsl_mixer. Each band contributes a cosine-weighted
/// hue/saturation/luminance delta (weights sum to exactly 1.0
/// at every hue — adopted 2026-12-24, replacing sigma-18
/// Gaussians that summed 0.50-1.50), gated by chroma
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
  for (int band = 0; band < 8; band++) {
    final double hs = grade.hslAt(band, 0) / 100.0;
    final double ss = grade.hslAt(band, 1) / 100.0;
    final double ls = grade.hslAt(band, 2) / 100.0;
    if (hs == 0 && ss == 0 && ls == 0) continue;
    final double centre = _hslBandCentres[band];
    final double leftSpan =
        (centre - _hslBandCentres[(band + 7) % 8]) % 360.0;
    final double rightSpan =
        (_hslBandCentres[(band + 1) % 8] - centre) % 360.0;
    double dist = (hue - centre + 180.0) % 360.0 - 180.0;
    if (dist < -180.0) dist += 360.0;
    final double span = dist < 0 ? leftSpan : rightSpan;
    final double w = (dist.abs() < span
            ? 0.5 + 0.5 * math.cos(math.pi * dist / span)
            : 0.0) *
        gate;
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
/// inversion the toolbox's _project_temperature_tint performs,
/// re-derived for the fix-round-4 ratio gains: the R/B ratio
/// sets temperature through ln(ratio) / 0.48 — the gains are
/// exp(0.22t) / exp(−0.26t) — the green residual then sets tint
/// through −ln(green) / 0.12, green's gain being exp(−0.12ti)),
/// the median-luma ratio sets exposure, and
/// the percentile-spread ratio sets contrast in place of the
/// toolbox's curve-based tone alignment. Bounded adaptation,
/// stated plainly: same targets and same knob projection, from
/// summary statistics instead of full histograms.
/// Exact inversion of the temperature/tint ratio gains
/// (2026-12-25 v2): desired gains g satisfy
/// ln(gr/gg) = 0.22t + 0.18ti and ln(gb/gg) = -0.26t + 0.18ti
/// (tint's 0.06 R/B terms included), a 2x2 linear system in log
/// space. The old projection ignored tint in R/B and recovered
/// tint from the green residual alone — round-trip error up to
/// 30 tint slider points at strong tint; exact solve is 0.
({double temperature, double tint}) projectTempTint(
    double gr, double gg, double gb) {
  final double lr = math.log(math.max(gr, 1e-6));
  final double lg = math.log(math.max(gg, 1e-6));
  final double lb = math.log(math.max(gb, 1e-6));
  final double t = ((lr - lb) / 0.48).clamp(-1.0, 1.0).toDouble();
  final double ti = ((0.26 * (lr - lg) + 0.22 * (lb - lg)) / 0.0864)
      .clamp(-1.0, 1.0)
      .toDouble();
  return (temperature: t, tint: ti);
}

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
  final ({double temperature, double tint}) proj =
      projectTempTint(relR, relG, relB);
  final double temperature = proj.temperature;
  final double tint = proj.tint;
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
  // The temperature factor is 1.125, rescaled from 1.5 exactly
  // as color_grade.py's fix round 4 rescaled its grey-world
  // factor (1.5 × 0.36/0.48) when the temperature axis widened
  // from 0.18 to the 0.22/0.26 split — the suggestion's
  // effective R/B correction is unchanged. Tint's coefficients
  // did not move, so its factor stays 1.5.
  final int temperature =
      (clampUnit((a.meanB - a.meanR) * 1.125, -0.6, 0.6) * 100).round();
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

/// Clamped smoothstep 3t^2-2t^3 — color_grade.py's
/// _smoothstep01.
double _smoothstep01(double t) {
  final double tc = _clamp01(t);
  return tc * tc * (3.0 - 2.0 * tc);
}

/// Weight 1 inside [lo, hi], smoothstep-feathered OUTSIDE it
/// over [featherExtent] per side, the extent clamped at the
/// [0, 1] domain ends (a band set to exclude black reaches 0
/// AT black). Extent 0 is a hard step. A direct port of
/// color_grade.py's _band_weight.
double _bandWeight(
    double value, double lo, double hi, double featherExtent) {
  if (featherExtent <= 1e-9) {
    return (value >= lo && value <= hi) ? 1.0 : 0.0;
  }
  final double belowExtent = math.min(featherExtent, lo);
  final double aboveExtent = math.min(featherExtent, 1.0 - hi);
  final double below = belowExtent > 1e-9
      ? _smoothstep01((value - (lo - belowExtent)) / belowExtent)
      : (value >= lo ? 1.0 : 0.0);
  final double above = aboveExtent > 1e-9
      ? _smoothstep01(((hi + aboveExtent) - value) / aboveExtent)
      : (value <= hi ? 1.0 : 0.0);
  return math.min(below, above);
}

/// The Qualifier selection weight (0..1) of one colour — a
/// direct port of color_grade.py's _compute_range_mask
/// (audited +85 form), minus the spatial matte blur, which
/// no per-colour function can express (the native photo
/// compositor blurs the matte; see QualifierSettings.blur).
/// Dimension weights multiply; an unconstrained dimension
/// contributes 1. Hue selection is gated by chroma
/// (cmax-cmin: 0 at <=0.02, 1 at >=0.10) so neutrals are
/// never painted by a hue selection. Cross-checked against
/// the Python engine on a hue x sat x luma grid (max abs
/// diff at float noise; see the +85 ship report).
double rangeMaskWeight(
    double r, double g, double b, QualifierSettings q) {
  double weight = 1.0;
  (double, double, double)? hsl;
  (double, double, double) getHsl() => hsl ??= _rgbToHsl(r, g, b);
  final double? centre = q.hueCenter;
  if (centre != null && q.hueWidth < 360.0) {
    final (double hue, double sat, double lum) = getHsl();
    final double half = q.hueWidth * 0.5;
    final double dist =
        (((hue - centre + 180.0) % 360.0) - 180.0).abs();
    final double featherDeg = q.feather * 60.0;
    final double hueW = featherDeg > 1e-9
        ? _smoothstep01((half + featherDeg - dist) / featherDeg)
        : (dist <= half ? 1.0 : 0.0);
    // Chroma exactly as Python derives it from HSL:
    // sat * (1 - |2*lum - 1|) == cmax - cmin.
    final double chroma = sat * (1.0 - (2.0 * lum - 1.0).abs());
    final double chromaGate = _smoothstep01((chroma - 0.02) / 0.08);
    weight = weight * hueW * chromaGate;
  }
  if (q.satMin > 0.0 || q.satMax < 1.0) {
    final (_, double sat, _) = getHsl();
    weight = weight * _bandWeight(sat, q.satMin, q.satMax, q.feather * 0.25);
  }
  if (q.lumaMin > 0.0 || q.lumaMax < 1.0) {
    final double luma = _luma(r, g, b);
    weight =
        weight * _bandWeight(luma, q.lumaMin, q.lumaMax, q.feather * 0.25);
  }
  return weight;
}

/// The Qualifier's scoped mini-grade on one colour: exposure
/// (the base grade's linear-light gain + highlight shoulder,
/// stops = v/50), then saturation (luma mix, multiplier
/// 1+v/100, as the base grade), then hue shift in degrees
/// (HSL rotation; neutrals have no hue and do not move).
/// The native photo compositor carries a Kotlin twin of
/// exactly this maths for its per-pixel pass.
(double, double, double) applyQualifierMini(
    double r, double g, double b, QualifierSettings q) {
  if (q.exposure != 0) {
    final double stops = q.exposure / 50.0;
    final double gain = math.pow(2.0, stops).toDouble();
    double expose(double c) {
      double lin = _srgbToLinear(c) * gain;
      if (stops > 0.0 && lin > 0.70) {
        lin = 0.70 + 0.30 * (1.0 - math.exp(-(lin - 0.70) / 0.30));
      }
      return _clamp01(_linearToSrgb(lin));
    }

    r = expose(r);
    g = expose(g);
    b = expose(b);
  }
  if (q.saturation != 0) {
    final double l = _luma(r, g, b);
    final double m = 1.0 + q.saturation / 100.0;
    r = _clamp01(l + (r - l) * m);
    g = _clamp01(l + (g - l) * m);
    b = _clamp01(l + (b - l) * m);
  }
  if (q.hueShift != 0) {
    final (double hue, double sat, double lum) = _rgbToHsl(r, g, b);
    if (sat > 1e-7) {
      (r, g, b) = _hslToRgb(hue + q.hueShift, sat, lum);
    }
  }
  return (r, g, b);
}

/// HSL of one colour for the eyedropper seed: hue degrees
/// 0..360, HSL saturation, Rec.709 luma, and chroma
/// (cmax-cmin, the hue gate's input — a tapped near-neutral
/// has no meaningful hue and the panel says so instead of
/// seeding a random centre).
({double hue, double sat, double luma, double chroma})
    qualifierSeedOf(double r, double g, double b) {
  final (double hue, double sat, double lum) = _rgbToHsl(r, g, b);
  return (
    hue: hue,
    sat: sat,
    luma: _luma(r, g, b),
    chroma: sat * (1.0 - (2.0 * lum - 1.0).abs()),
  );
}

/// Dark-channel dehaze on raw RGBA — the web twin of
/// color_grade.py's _apply_dehaze (and the native spatial
/// pass). Dehaze is spatial, so it cannot ride the LUT or
/// the web grade matrix; before this, the browser compositor
/// silently dropped it and the slider did nothing on web
/// (brother's test, 2026-12-22). [amount] is the slider
/// value -100..100: positive clears haze, negative adds a
/// uniform veil. Returns a new buffer; alpha untouched.
Uint8List applyDehazeRgba(
    Uint8List rgba, int width, int height, int amount) {
  final Uint8List out = Uint8List.fromList(rgba);
  if (amount == 0 || width <= 0 || height <= 0) return out;
  final double a = (amount / 100.0).clamp(-1.0, 1.0).toDouble();
  final int n = width * height;
  // Airlight: brightest colour among the top 0.1% darkest-
  // channel pixels (color_grade.py _estimate_haze), clipped
  // to [0.25, 0.98] per channel.
  final List<int> darkHist = List<int>.filled(256, 0);
  for (int i = 0; i < n; i++) {
    final int o = i * 4;
    int d = rgba[o];
    if (rgba[o + 1] < d) d = rgba[o + 1];
    if (rgba[o + 2] < d) d = rgba[o + 2];
    darkHist[d]++;
  }
  final int topCount = math.max(1, (n * 0.001).round());
  int threshold = 255;
  int seen = 0;
  for (int v = 255; v >= 0; v--) {
    seen += darkHist[v];
    if (seen >= topCount) {
      threshold = v;
      break;
    }
  }
  double airR = 0, airG = 0, airB = 0;
  for (int i = 0; i < n; i++) {
    final int o = i * 4;
    int d = rgba[o];
    if (rgba[o + 1] < d) d = rgba[o + 1];
    if (rgba[o + 2] < d) d = rgba[o + 2];
    if (d >= threshold) {
      if (rgba[o] > airR) airR = rgba[o].toDouble();
      if (rgba[o + 1] > airG) airG = rgba[o + 1].toDouble();
      if (rgba[o + 2] > airB) airB = rgba[o + 2].toDouble();
    }
  }
  airR = (airR / 255.0).clamp(0.25, 0.98).toDouble();
  airG = (airG / 255.0).clamp(0.25, 0.98).toDouble();
  airB = (airB / 255.0).clamp(0.25, 0.98).toDouble();
  if (a < 0) {
    final double veil = 0.65 * -a;
    for (int i = 0; i < n; i++) {
      final int o = i * 4;
      out[o] = _dehazeByte(rgba[o] / 255.0 * (1 - veil) + airR * veil);
      out[o + 1] =
          _dehazeByte(rgba[o + 1] / 255.0 * (1 - veil) + airG * veil);
      out[o + 2] =
          _dehazeByte(rgba[o + 2] / 255.0 * (1 - veil) + airB * veil);
    }
    return out;
  }
  // Eroded dark channel of the airlight-normalised image,
  // approximated by block minima (cell ~ patch/2, min over
  // the 3x3 neighbouring cells) — same patch rule as Python.
  int patch = math.max(3, math.min(15, math.min(width, height) ~/ 16));
  if (patch % 2 == 0) patch += 1;
  final int cell = math.max(1, patch ~/ 2);
  final int gw = (width + cell - 1) ~/ cell;
  final int gh = (height + cell - 1) ~/ cell;
  final Float64List grid = Float64List(gw * gh)
    ..fillRange(0, gw * gh, 1.0);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final int o = (y * width + x) * 4;
      double d = rgba[o] / 255.0 / airR;
      final double dg = rgba[o + 1] / 255.0 / airG;
      final double db = rgba[o + 2] / 255.0 / airB;
      if (dg < d) d = dg;
      if (db < d) d = db;
      final int gi = (y ~/ cell) * gw + (x ~/ cell);
      if (d < grid[gi]) grid[gi] = d;
    }
  }
  final double omega = 0.85 * a;
  for (int y = 0; y < height; y++) {
    final int cy = y ~/ cell;
    for (int x = 0; x < width; x++) {
      final int cx = x ~/ cell;
      double darkNorm = 1.0;
      for (int gy = cy - 1; gy <= cy + 1; gy++) {
        if (gy < 0 || gy >= gh) continue;
        for (int gx = cx - 1; gx <= cx + 1; gx++) {
          if (gx < 0 || gx >= gw) continue;
          final double v = grid[gy * gw + gx];
          if (v < darkNorm) darkNorm = v;
        }
      }
      double t = (1.0 - omega * darkNorm).clamp(0.18, 1.0).toDouble();
      // Bright-patch guard (Python v7): never extrapolate
      // bright surfaces away from the airlight.
      final double floor = 0.60 * darkNorm;
      if (t < floor) t = floor;
      final int o = (y * width + x) * 4;
      out[o] = _dehazeByte((rgba[o] / 255.0 - airR) / t + airR);
      out[o + 1] =
          _dehazeByte((rgba[o + 1] / 255.0 - airG) / t + airG);
      out[o + 2] =
          _dehazeByte((rgba[o + 2] / 255.0 - airB) / t + airB);
    }
  }
  return out;
}

int _dehazeByte(double v) =>
    (v.clamp(0.0, 1.0).toDouble() * 255).round();
/// Purple-fringe defringe on raw RGBA (2026-12-25, replaces the
/// 2026-12-24 chroma-median version, which re-measured worse on
/// clean pictures: MAE 0.254 vs 0.003 here at amount 100).
/// Only purple pixels on hard luma edges move toward a
/// green-anchored target (r/b capped at g+0.02; fringe MAE
/// 0.442 -> 0.414 vs desaturate-to-luma); radial lens fringes
/// are the CA Red/Blue correction's job. [amount] 0..100,
/// 0 = exact identity. Twin of color_grade.py _apply_defringe
/// / sharpen_ca_tools.py.
Uint8List applyDefringeRgba(Uint8List rgba, int w, int h, int amount) {
  if (amount <= 0 || w < 3 || h < 3) return rgba;
  final double amt = (amount / 100.0).clamp(0.0, 1.0).toDouble();
  final int n = w * h;
  final Float64List y = _lumaPlane(rgba, n);
  final double scale = math.max(w, h) / 1080.0;
  final int rad = math.max(1, (3 * scale).round());
  final Uint8List out = Uint8List.fromList(rgba);
  for (int yy = 0; yy < h; yy++) {
    for (int xx = 0; xx < w; xx++) {
      final int i = yy * w + xx;
      final int o = i * 4;
      final double purple =
          ((math.min(rgba[o], rgba[o + 2]) - rgba[o + 1]) / 255.0 * 6)
              .clamp(0.0, 1.0).toDouble();
      if (purple <= 0) continue;
      double lo = 1.0, hi = 0.0;
      for (int dy = -rad; dy <= rad; dy++) {
        final int cy = (yy + dy).clamp(0, h - 1).toInt();
        for (int dx = -rad; dx <= rad; dx++) {
          final int cx = (xx + dx).clamp(0, w - 1).toInt();
          final double v = y[cy * w + cx];
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
      final double edge =
          ((hi - lo - 0.25) / 0.25).clamp(0.0, 1.0).toDouble();
      final double t = amt * edge * purple;
      if (t <= 0) continue;
      final double cap = rgba[o + 1] / 255.0 + 0.02;
      for (int c = 0; c < 3; c++) {
        final double v = rgba[o + c] / 255.0;
        final double target = c == 1 ? v : math.min(v, cap);
        out[o + c] =
            ((v * (1 - t) + target * t).clamp(0.0, 1.0) * 255).round();
      }
    }
  }
  return out;
}

/// Sharpen Amount/Radius/Detail/Masking on raw RGBA (2026-12-25):
/// luma-only, soft noise-adaptive detail threshold, halo clamp
/// to the neighbourhood range (+ Detail allowance); masking
/// keeps skin/sky (flat areas) untouched. v2 high-pass is a
/// noise-adaptive hybrid: dual-band detail on clean pictures,
/// blending to 3-iteration Richardson-Lucy as measured noise
/// rises (blur-recovery +0.24..+0.47 dB clean, +0.28..+0.46
/// noisy vs v1 on other pictures). Twin of
/// tools/sharpen_ca_tools.py (box-pass Gaussian approximation
/// here). [amount] 0..100 maps to engine 0..1.6 (50 = the
/// proven 0.8), [radiusTenths] 5..30 is radius px at a 1080
/// long edge, [detail]/[masking] 0..100.
Uint8List applySharpenRgba(Uint8List rgba, int w, int h, int amount,
    {int radiusTenths = 10, int detail = 25, int masking = 0}) {
  if (amount <= 0 || w < 3 || h < 3) return rgba;
  final double amt = (amount / 100.0).clamp(0.0, 1.0).toDouble() * 1.6;
  final double det = (detail / 100.0).clamp(0.0, 1.0).toDouble();
  final double mask = (masking / 100.0).clamp(0.0, 1.0).toDouble();
  final int n = w * h;
  final Float64List y = _lumaPlane(rgba, n);
  final double scale = math.max(w, h) / 1080.0;
  final double sigma =
      math.max(radiusTenths.clamp(5, 30) / 10.0 * scale, 0.3);
  final int rad = math.max(1, sigma.round());
  final Float64List blur = _boxBlurPlane(y, w, h, rad, passes: 3);
  final double noise =
      estimateNoiseSigmaLevelsRgba(rgba, w, h) / 255.0;
  // Hybrid high-pass plane (v2, see doc comment).
  final Float64List blurHalf = rad <= 1
      ? _boxBlurPlane(y, w, h, 1, passes: 1)
      : _boxBlurPlane(y, w, h, math.max(1, rad ~/ 2), passes: 3);
  final Float64List hpPlane = Float64List(n);
  for (int i = 0; i < n; i++) {
    hpPlane[i] = (y[i] - blur[i]) + 0.5 * (blurHalf[i] - blur[i]);
  }
  final double rlMix =
      ((noise - 1.5 / 255.0) / (2.0 / 255.0)).clamp(0.0, 1.0).toDouble();
  if (rlMix > 0) {
    Float64List est = Float64List(n);
    for (int i = 0; i < n; i++) {
      est[i] = y[i].clamp(1e-4, 1.0).toDouble();
    }
    for (int iter = 0; iter < 3; iter++) {
      final Float64List conv = _boxBlurPlane(est, w, h, rad, passes: 3);
      final Float64List ratio = Float64List(n);
      for (int i = 0; i < n; i++) {
        ratio[i] = y[i] / math.max(conv[i], 1e-4);
      }
      final Float64List corr = _boxBlurPlane(ratio, w, h, rad, passes: 3);
      for (int i = 0; i < n; i++) {
        est[i] *= corr[i];
      }
    }
    for (int i = 0; i < n; i++) {
      hpPlane[i] =
          (1 - rlMix) * hpPlane[i] + rlMix * (est[i] - y[i]);
    }
  }
  final double thr = 0.012 * (1 - det) + 2.0 * noise;
  final double t2 = thr * thr + 1e-12;
  final double over = 0.08 * det * det;
  Float64List? edgePlane;
  if (mask > 0) {
    final Float64List g = _boxBlurPlane(
        y, w, h, math.max(1, (1.2 * scale).round()), passes: 3);
    edgePlane = Float64List(n);
    for (int yy = 1; yy < h - 1; yy++) {
      for (int xx = 1; xx < w - 1; xx++) {
        final int i = yy * w + xx;
        final double gx = g[i - w + 1] + 2 * g[i + 1] + g[i + w + 1] -
            g[i - w - 1] - 2 * g[i - 1] - g[i + w - 1];
        final double gy = g[i + w - 1] + 2 * g[i + w] + g[i + w + 1] -
            g[i - w - 1] - 2 * g[i - w] - g[i - w + 1];
        edgePlane[i] = math.sqrt(gx * gx + gy * gy);
      }
    }
  }
  final Uint8List out = Uint8List.fromList(rgba);
  for (int yy = 0; yy < h; yy++) {
    for (int xx = 0; xx < w; xx++) {
      final int i = yy * w + xx;
      double hp = hpPlane[i];
      hp = hp * hp * hp / (hp * hp + t2);
      double sharp = y[i] + amt * 1.5 * hp;
      double lo = 1.0, hi = 0.0;
      for (int dy = -rad; dy <= rad; dy++) {
        final int cy = (yy + dy).clamp(0, h - 1).toInt();
        for (int dx = -rad; dx <= rad; dx++) {
          final int cx = (xx + dx).clamp(0, w - 1).toInt();
          final double v = y[cy * w + cx];
          if (v < lo) lo = v;
          if (v > hi) hi = v;
        }
      }
      sharp = sharp.clamp(lo - over, hi + over).toDouble();
      double delta = sharp - y[i];
      if (edgePlane != null) {
        final double mthr = 0.6 * mask;
        delta *= ((edgePlane[i] - 0.5 * mthr) / math.max(mthr, 1e-4))
            .clamp(0.0, 1.0).toDouble();
      }
      if (delta == 0) continue;
      final int o = i * 4;
      for (int c = 0; c < 3; c++) {
        out[o + c] =
            ((rgba[o + c] / 255.0 + delta).clamp(0.0, 1.0) * 255).round();
      }
    }
  }
  return out;
}

/// Radial chromatic-aberration correction on raw RGBA
/// (2026-12-25): red/blue channels resampled by a radial scale
/// about the frame centre. Sliders -100..100 map to scale
/// 1 +/- 0.006. Catmull-Rom cubic sampling (v2; bilinear
/// measured fringe MAE 0.326 vs cubic 0.243). Twin of
/// sharpen_ca_tools.py (Lanczos4 there, 0.227).
Uint8List applyCaRgba(Uint8List rgba, int w, int h, int caRed, int caBlue) {
  if ((caRed == 0 && caBlue == 0) || w < 3 || h < 3) return rgba;
  final Uint8List out = Uint8List.fromList(rgba);
  double cubic(double p0, double p1, double p2, double p3, double t) {
    final double t2 = t * t;
    final double t3 = t2 * t;
    return 0.5 *
        ((2 * p1) +
            (-p0 + p2) * t +
            (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
            (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
  }

  double sample(int c, double fx, double fy) {
    final int x1 = fx.floor();
    final int y1 = fy.floor();
    final double tx = fx - x1;
    final double ty = fy - y1;
    double px(int xx, int yy) =>
        rgba[(yy.clamp(0, h - 1).toInt() * w +
                xx.clamp(0, w - 1).toInt()) *
            4 +
        c].toDouble();
    final List<double> rows = <double>[];
    for (int j = -1; j <= 2; j++) {
      rows.add(cubic(px(x1 - 1, y1 + j), px(x1, y1 + j),
          px(x1 + 1, y1 + j), px(x1 + 2, y1 + j), tx));
    }
    return cubic(rows[0], rows[1], rows[2], rows[3], ty);
  }

  final double cx = (w - 1) / 2.0;
  final double cy = (h - 1) / 2.0;
  for (int yy = 0; yy < h; yy++) {
    for (int xx = 0; xx < w; xx++) {
      final int o = (yy * w + xx) * 4;
      if (caRed != 0) {
        final double s = 1 + caRed.clamp(-100, 100) * 0.00006;
        out[o] = sample(0, cx + (xx - cx) * s, cy + (yy - cy) * s)
            .round().clamp(0, 255).toInt();
      }
      if (caBlue != 0) {
        final double s = 1 + caBlue.clamp(-100, 100) * 0.00006;
        out[o + 2] = sample(2, cx + (xx - cx) * s, cy + (yy - cy) * s)
            .round().clamp(0, 255).toInt();
      }
    }
  }
  return out;
}

/// Auto CA estimate (2026-12-25): the red/blue radial scales
/// whose gradients best correlate with green, searched on a
/// <=360px copy. Returns CA Red/Blue slider values (-100..100).
/// Twin of sharpen_ca_tools.estimate_ca (720px there).
({int caRed, int caBlue}) estimateCaRgba(Uint8List rgba, int w, int h) {
  if (w < 16 || h < 16) return (caRed: 0, caBlue: 0);
  final int step = math.max(1, (math.max(w, h) / 360).ceil());
  final int sw = w ~/ step;
  final int sh = h ~/ step;
  if (sw < 16 || sh < 16) return (caRed: 0, caBlue: 0);
  final List<Float64List> planes = <Float64List>[];
  for (int c = 0; c < 3; c++) {
    final Float64List plane = Float64List(sw * sh);
    for (int yy = 0; yy < sh; yy++) {
      for (int xx = 0; xx < sw; xx++) {
        plane[yy * sw + xx] =
            rgba[((yy * step) * w + xx * step) * 4 + c] / 255.0;
      }
    }
    planes.add(plane);
  }
  Float64List grad(Float64List p) {
    final Float64List g = Float64List(sw * sh);
    for (int yy = 1; yy < sh - 1; yy++) {
      for (int xx = 1; xx < sw - 1; xx++) {
        final int i = yy * sw + xx;
        final double gx = p[i - sw + 1] + 2 * p[i + 1] + p[i + sw + 1] -
            p[i - sw - 1] - 2 * p[i - 1] - p[i + sw - 1];
        final double gy = p[i + sw - 1] + 2 * p[i + sw] + p[i + sw + 1] -
            p[i - sw - 1] - 2 * p[i - sw] - p[i - sw + 1];
        g[i] = math.sqrt(gx * gx + gy * gy);
      }
    }
    return g;
  }

  final int m = (0.006 * math.max(sw, sh)).round() + 3;
  final Float64List green = grad(planes[1]);
  double gMean = 0;
  int cnt = 0;
  for (int yy = m; yy < sh - m; yy++) {
    for (int xx = m; xx < sw - m; xx++) {
      gMean += green[yy * sw + xx];
      cnt++;
    }
  }
  if (cnt == 0) return (caRed: 0, caBlue: 0);
  gMean /= cnt;
  double gNorm = 0;
  for (int yy = m; yy < sh - m; yy++) {
    for (int xx = m; xx < sw - m; xx++) {
      final double d = green[yy * sw + xx] - gMean;
      gNorm += d * d;
    }
  }
  gNorm = math.sqrt(gNorm);
  if (gNorm < 1e-9) return (caRed: 0, caBlue: 0);
  int estimateChannel(int c) {
    final List<double> scores = <double>[];
    for (int si = 0; si < 25; si++) {
      final double s = 1 - 0.006 + si * (0.012 / 24);
      final Float64List warped = Float64List(sw * sh);
      final double cx = (sw - 1) / 2.0;
      final double cy = (sh - 1) / 2.0;
      for (int yy = 0; yy < sh; yy++) {
        for (int xx = 0; xx < sw; xx++) {
          final double fx = cx + (xx - cx) * s;
          final double fy = cy + (yy - cy) * s;
          final int x0 = fx.floor().clamp(0, sw - 1).toInt();
          final int y0 = fy.floor().clamp(0, sh - 1).toInt();
          final int x1 = math.min(x0 + 1, sw - 1);
          final int y1 = math.min(y0 + 1, sh - 1);
          final double tx = (fx - x0).clamp(0.0, 1.0).toDouble();
          final double ty = (fy - y0).clamp(0.0, 1.0).toDouble();
          warped[yy * sw + xx] =
              (planes[c][y0 * sw + x0] * (1 - tx) +
                      planes[c][y0 * sw + x1] * tx) *
                  (1 - ty) +
              (planes[c][y1 * sw + x0] * (1 - tx) +
                      planes[c][y1 * sw + x1] * tx) *
                  ty;
        }
      }
      final Float64List g = grad(warped);
      double mean = 0;
      for (int yy = m; yy < sh - m; yy++) {
        for (int xx = m; xx < sw - m; xx++) {
          mean += g[yy * sw + xx];
        }
      }
      mean /= cnt;
      double dot = 0, norm = 0;
      for (int yy = m; yy < sh - m; yy++) {
        for (int xx = m; xx < sw - m; xx++) {
          final int i = yy * sw + xx;
          final double d = g[i] - mean;
          dot += d * (green[i] - gMean);
          norm += d * d;
        }
      }
      scores.add(dot / (math.sqrt(norm) * gNorm + 1e-9));
    }
    int best = 0;
    for (int i = 1; i < scores.length; i++) {
      if (scores[i] > scores[best]) best = i;
    }
    double scale = 1 - 0.006 + best * (0.012 / 24);
    if (best > 0 && best < scores.length - 1) {
      final double a = scores[best - 1];
      final double b = scores[best];
      final double cc = scores[best + 1];
      final double denom = a - 2 * b + cc;
      if (denom < -1e-12) {
        scale += 0.5 * (a - cc) / denom * (0.012 / 24);
      }
    }
    return ((scale - 1) / 0.00006).round().clamp(-100, 100).toInt();
  }

  return (caRed: estimateChannel(0), caBlue: estimateChannel(2));
}


/// Noise-aware auto noise reduction on raw RGBA (2026-12-24,
/// pro_clarify v4.2 check): measures noise with an Immerkaer
/// Laplacian-MAD estimate on luma, maps it to the grid-searched
/// best (luminance, color, detail) anchors, and runs the same
/// YCrCb bilateral + chroma-blur NR as color_grade.py. Clean
/// pictures (est <= 1 level) and amount 0 are exact identity.
/// [amount] 0..100 scales the mapped strengths.
double estimateNoiseSigmaLevelsRgba(Uint8List rgba, int w, int h) {
  if (w < 3 || h < 3) return 0;
  double luma(int x, int y) {
    final int o = (y * w + x) * 4;
    return 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
  }
  final int step = math.max(1, math.max(w, h) ~/ 1024);
  final List<double> resp = <double>[];
  for (int y = step; y < h - step; y += step) {
    for (int x = step; x < w - step; x += step) {
      final double r = luma(x - step, y - step) - 2 * luma(x, y - step) +
          luma(x + step, y - step) - 2 * luma(x - step, y) +
          4 * luma(x, y) - 2 * luma(x + step, y) +
          luma(x - step, y + step) - 2 * luma(x, y + step) +
          luma(x + step, y + step);
      resp.add(r.abs());
    }
  }
  if (resp.isEmpty) return 0;
  resp.sort();
  final double med = resp[resp.length ~/ 2];
  final double sigma =
      med * math.sqrt(math.pi / 2) / (6 * 0.67448975);
  return sigma.clamp(0.0, 64.0).toDouble();
}

/// (luminance, color, detail) for an estimated noise level;
/// anchors grid-searched on other pictures, twin of
/// color_grade.py auto_nr_params.
(double, double, double) autoNrParams(double estLevels) {
  const List<(double, double, double)> a = <(double, double, double)>[
    (1.0, 0.0, 1.0), (2.0, 0.4, 1.0), (3.6, 0.7, 1.0),
    (6.8, 0.85, 1.0), (12.8, 1.0, 0.75), (19.0, 1.0, 0.5),
    (30.0, 1.0, 0.35),
  ];
  if (estLevels <= a.first.$1) return (0, 0, 1);
  for (int i = 0; i < a.length - 1; i++) {
    if (estLevels <= a[i + 1].$1) {
      final double t =
          (estLevels - a[i].$1) / (a[i + 1].$1 - a[i].$1);
      final double lum = a[i].$2 + (a[i + 1].$2 - a[i].$2) * t;
      return (lum, lum, a[i].$3 + (a[i + 1].$3 - a[i].$3) * t);
    }
  }
  return (a.last.$2, a.last.$2, a.last.$3);
}

Uint8List applyAutoNrRgba(Uint8List rgba, int w, int h, int amount) {
  if (amount <= 0 || w < 3 || h < 3) return rgba;
  final (double aLum, double aCol, double detail) =
      autoNrParams(estimateNoiseSigmaLevelsRgba(rgba, w, h));
  final double scale = (amount / 100.0).clamp(0.0, 1.0).toDouble();
  final double lumAmt = aLum * scale;
  final double colAmt = aCol * scale;
  if (lumAmt <= 0 && colAmt <= 0) return rgba;
  final int n = w * h;
  final Float64List y = Float64List(n);
  final Float64List cr = Float64List(n);
  final Float64List cb = Float64List(n);
  for (int i = 0; i < n; i++) {
    final int o = i * 4;
    final double r = rgba[o] / 255.0;
    final double g = rgba[o + 1] / 255.0;
    final double b = rgba[o + 2] / 255.0;
    final double yy = 0.299 * r + 0.587 * g + 0.114 * b;
    y[i] = yy;
    cr[i] = 0.713 * (r - yy) + 0.5;
    cb[i] = 0.564 * (b - yy) + 0.5;
  }
  int refl(int v, int m) {
    if (m <= 1) return 0;
    while (v < 0 || v >= m) {
      v = v < 0 ? -v : 2 * m - 2 - v;
    }
    return v;
  }
  if (lumAmt > 0) {
    final double sigmaColor = 0.45 * (1.0 - 0.87 * detail);
    final double invRange = 1.0 / (2 * sigmaColor * sigmaColor);
    final Float64List ys = Float64List(n);
    for (int yy = 0; yy < h; yy++) {
      for (int xx = 0; xx < w; xx++) {
        final int i = yy * w + xx;
        final double y0 = y[i];
        double wsum = 0, ysum = 0;
        for (int dy = -2; dy <= 2; dy++) {
          final int row = refl(yy + dy, h) * w;
          for (int dx = -2; dx <= 2; dx++) {
            final int j = row + refl(xx + dx, w);
            final double d = y[j] - y0;
            final double wgt =
                math.exp(-(dx * dx + dy * dy) / 8.0) *
                    math.exp(-(d * d) * invRange);
            wsum += wgt;
            ysum += wgt * y[j];
          }
        }
        ys[i] = wsum > 1e-12 ? ysum / wsum : y0;
      }
    }
    for (int i = 0; i < n; i++) {
      y[i] = (y[i] * (1 - lumAmt) + ys[i] * lumAmt)
          .clamp(0.0, 1.0).toDouble();
    }
  }
  final double colEff =
      lumAmt > 0 ? math.max(colAmt, 0.75 * lumAmt) : colAmt;
  if (colEff > 0) {
    // Three box passes approximate the Gaussian chroma blur
    // (sigma 0.6 + 2.4 * colEff in color_grade.py).
    final int rad = math.max(1, (0.6 + 2.4 * colEff).round());
    Float64List box(Float64List src) {
      Float64List cur = src;
      for (int pass = 0; pass < 3; pass++) {
        final Float64List tmp = Float64List(n);
        for (int yy = 0; yy < h; yy++) {
          for (int xx = 0; xx < w; xx++) {
            double s = 0;
            for (int dx = -rad; dx <= rad; dx++) {
              s += cur[yy * w + refl(xx + dx, w)];
            }
            tmp[yy * w + xx] = s / (2 * rad + 1);
          }
        }
        final Float64List out2 = Float64List(n);
        for (int yy = 0; yy < h; yy++) {
          for (int xx = 0; xx < w; xx++) {
            double s = 0;
            for (int dy = -rad; dy <= rad; dy++) {
              s += tmp[refl(yy + dy, h) * w + xx];
            }
            out2[yy * w + xx] = s / (2 * rad + 1);
          }
        }
        cur = out2;
      }
      return cur;
    }
    final Float64List crs = box(cr);
    final Float64List cbs = box(cb);
    for (int i = 0; i < n; i++) {
      cr[i] = (cr[i] * (1 - colEff) + crs[i] * colEff)
          .clamp(0.0, 1.0).toDouble();
      cb[i] = (cb[i] * (1 - colEff) + cbs[i] * colEff)
          .clamp(0.0, 1.0).toDouble();
    }
  }
  final Uint8List out = Uint8List.fromList(rgba);
  for (int i = 0; i < n; i++) {
    final int o = i * 4;
    final double crv = cr[i] - 0.5;
    final double cbv = cb[i] - 0.5;
    out[o] = ((y[i] + 1.403 * crv).clamp(0.0, 1.0) * 255).round();
    out[o + 1] =
        ((y[i] - 0.714 * crv - 0.344 * cbv).clamp(0.0, 1.0) * 255)
            .round();
    out[o + 2] = ((y[i] + 1.773 * cbv).clamp(0.0, 1.0) * 255).round();
  }
  return out;
}

/// Web spatial grade passes (2026-12-25): Texture / Clarity /
/// Grain / Glow are spatial, so the web grade matrix cannot carry
/// them and the browser compositor silently dropped all four
/// sliders (the "web-drop" gap; Dehaze/Defringe/AutoNR got their
/// RGBA twins on 2026-12-22/24). These mirror the native GL
/// shader's formulas (NativeMedia FRAGMENT_SHADER) on raw RGBA:
/// texture = fine+mid detail, clarity = wide detail, both
/// midtone-weighted and halo-clamped; glow = bright-pass screen;
/// grain = seeded cell noise, midtone-weighted. Amounts are the
/// slider values; 0 = exact identity, alpha untouched.
Float64List _lumaPlane(Uint8List rgba, int n) {
  final Float64List y = Float64List(n);
  for (int i = 0; i < n; i++) {
    final int o = i * 4;
    y[i] = (0.2126 * rgba[o] + 0.7152 * rgba[o + 1] +
            0.0722 * rgba[o + 2]) /
        255.0;
  }
  return y;
}

Float64List _boxBlurPlane(Float64List src, int w, int h, int rad,
    {int passes = 2}) {
  if (rad <= 0) return Float64List.fromList(src);
  int refl(int v, int m) {
    if (m <= 1) return 0;
    while (v < 0 || v >= m) {
      v = v < 0 ? -v : 2 * m - 2 - v;
    }
    return v;
  }

  Float64List cur = src;
  for (int pass = 0; pass < passes; pass++) {
    final Float64List tmp = Float64List(w * h);
    for (int yy = 0; yy < h; yy++) {
      for (int xx = 0; xx < w; xx++) {
        double s = 0;
        for (int dx = -rad; dx <= rad; dx++) {
          s += cur[yy * w + refl(xx + dx, w)];
        }
        tmp[yy * w + xx] = s / (2 * rad + 1);
      }
    }
    final Float64List out = Float64List(w * h);
    for (int yy = 0; yy < h; yy++) {
      for (int xx = 0; xx < w; xx++) {
        double s = 0;
        for (int dy = -rad; dy <= rad; dy++) {
          s += tmp[refl(yy + dy, h) * w + xx];
        }
        out[yy * w + xx] = s / (2 * rad + 1);
      }
    }
    cur = out;
  }
  return cur;
}

Uint8List _applyLumaDelta(Uint8List rgba, int w, int h,
    Float64List delta) {
  final Uint8List out = Uint8List.fromList(rgba);
  final int n = w * h;
  for (int i = 0; i < n; i++) {
    if (delta[i] == 0) continue;
    final int o = i * 4;
    final double l = (0.2126 * rgba[o] + 0.7152 * rgba[o + 1] +
            0.0722 * rgba[o + 2]) /
        255.0;
    final double nl = (l + delta[i]).clamp(0.0, 1.0).toDouble();
    for (int c = 0; c < 3; c++) {
      final double v = rgba[o + c] / 255.0;
      final double nv = l > 0.00001
          ? (v * nl / l).clamp(0.0, 1.0).toDouble()
          : (v + delta[i]).clamp(0.0, 1.0).toDouble();
      out[o + c] = (nv * 255).round();
    }
  }
  return out;
}

/// Texture slider -100..100 on RGBA (web twin of the GL pass).
Uint8List applyTextureRgba(Uint8List rgba, int w, int h, int amount) {
  if (amount == 0 || w < 3 || h < 3) return rgba;
  final double a = (amount / 100.0).clamp(-1.0, 1.0).toDouble();
  final int n = w * h;
  final Float64List y = _lumaPlane(rgba, n);
  final int fineRad = math.max(1, (math.min(w, h) * 0.004).round());
  final int wideRad = math.max(2, (math.min(w, h) * 0.02).round());
  final Float64List fine = _boxBlurPlane(y, w, h, fineRad);
  final Float64List wide = _boxBlurPlane(y, w, h, wideRad);
  final Float64List delta = Float64List(n);
  for (int i = 0; i < n; i++) {
    final double detail = (y[i] - fine[i]) + 0.5 * (fine[i] - wide[i]);
    final double mid = 4 * y[i] * (1 - y[i]);
    delta[i] = (detail * mid * a * 0.75).clamp(-0.12, 0.12).toDouble();
  }
  return _applyLumaDelta(rgba, w, h, delta);
}

/// Clarity slider -100..100 on RGBA (web twin of the GL pass).
Uint8List applyClarityRgba(Uint8List rgba, int w, int h, int amount) {
  if (amount == 0 || w < 3 || h < 3) return rgba;
  final double a = (amount / 100.0).clamp(-1.0, 1.0).toDouble();
  final int n = w * h;
  final Float64List y = _lumaPlane(rgba, n);
  final int wideRad = math.max(2, (math.min(w, h) * 0.02).round());
  final Float64List wide = _boxBlurPlane(y, w, h, wideRad);
  final Float64List delta = Float64List(n);
  for (int i = 0; i < n; i++) {
    final double mid = 4 * y[i] * (1 - y[i]);
    delta[i] =
        ((y[i] - wide[i]) * mid * a * 1.25).clamp(-0.1765, 0.1765).toDouble();
  }
  return _applyLumaDelta(rgba, w, h, delta);
}

/// Glow slider 0..100 on RGBA: bright-pass blur screened back,
/// same recipe as the GL/CPU passes.
Uint8List applyGlowRgba(Uint8List rgba, int w, int h, int amount) {
  if (amount <= 0 || w < 3 || h < 3) return rgba;
  final double a = (amount / 100.0).clamp(0.0, 1.0).toDouble();
  final int n = w * h;
  final int rad = math.max(2, (math.min(w, h) * 0.03).round());
  final List<Float64List> bright = <Float64List>[];
  for (int c = 0; c < 3; c++) {
    final Float64List plane = Float64List(n);
    for (int i = 0; i < n; i++) {
      final double v = rgba[i * 4 + c] / 255.0;
      final double t = ((v - 0.55) / 0.4).clamp(0.0, 1.0).toDouble();
      plane[i] = t * t * (3 - 2 * t);
    }
    bright.add(_boxBlurPlane(plane, w, h, rad));
  }
  final Uint8List out = Uint8List.fromList(rgba);
  for (int i = 0; i < n; i++) {
    for (int c = 0; c < 3; c++) {
      final int o = i * 4 + c;
      final double v = rgba[o] / 255.0;
      final double screened = 1 - (1 - v) * (1 - bright[c][i] * a * 0.6);
      out[o] = ((v * (1 - a) + screened * a).clamp(0.0, 1.0) * 255).round();
    }
  }
  return out;
}

/// Grain slider 0..100 (+ size/roughness detail) on RGBA: seeded
/// cell noise, midtone-weighted, stable across refreshes — the
/// web twin of the GL/CPU grain. Roughness mixes a second hash
/// octave, like the shader's two-hash sum.
Uint8List applyGrainRgba(Uint8List rgba, int w, int h, int amount,
    {int size = 25, int roughness = 50}) {
  if (amount <= 0 || w < 1 || h < 1) return rgba;
  final double a = (amount / 100.0).clamp(0.0, 1.0).toDouble();
  final double cellPx = 1.0 + (size / 100.0) * 7.0;
  final double rough = (roughness / 100.0).clamp(0.0, 1.0).toDouble();
  double hash(int cx, int cy, int salt) {
    int v = (cx * 374761393 + cy * 668265263 + salt * 974634211) & 0x7fffffff;
    v = ((v ^ (v >> 13)) * 1274126177) & 0x7fffffff;
    return ((v ^ (v >> 16)) & 0xffff) / 65535.0;
  }

  // Bilinear value noise (2026-12-25 v2): the old cell noise was
  // hard squares — 64% of horizontal steps exactly zero, the rest
  // a cliff (p99 step 0.83). Smoothstep-interpolating the same
  // cell hashes gives continuous grain (p99 step 0.37, no zero
  // steps); amplitude rescaled x1.34 so grain std is unchanged.
  double valueNoise(double fx, double fy, int salt) {
    final int ix = fx.floor();
    final int iy = fy.floor();
    final double tx = fx - ix;
    final double ty = fy - iy;
    final double sx = tx * tx * (3 - 2 * tx);
    final double sy = ty * ty * (3 - 2 * ty);
    final double top =
        hash(ix, iy, salt) * (1 - sx) + hash(ix + 1, iy, salt) * sx;
    final double bottom = hash(ix, iy + 1, salt) * (1 - sx) +
        hash(ix + 1, iy + 1, salt) * sx;
    return top * (1 - sy) + bottom * sy;
  }

  final Uint8List out = Uint8List.fromList(rgba);
  for (int yy = 0; yy < h; yy++) {
    for (int xx = 0; xx < w; xx++) {
      final int i = yy * w + xx;
      final int o = i * 4;
      final double l = (0.2126 * rgba[o] + 0.7152 * rgba[o + 1] +
              0.0722 * rgba[o + 2]) /
          255.0;
      final double fx = xx / cellPx - 0.5;
      final double fy = yy / cellPx - 0.5;
      final double noise = (valueNoise(fx, fy, 17) +
              rough * valueNoise(fx, fy, 29) -
              (0.5 + 0.5 * rough)) *
          1.34;
      final double mid = 0.35 + 0.65 * 4 * l * (1 - l);
      final double d = noise * a * 0.065 * mid * 255;
      for (int c = 0; c < 3; c++) {
        out[o + c] = (rgba[o + c] + d).round().clamp(0, 255).toInt();
      }
    }
  }
  return out;
}

/// Lens-blur region on RGBA (2026-12-25): the drawn region is
/// the sharp subject; OUTSIDE it a disc-aperture blur with
/// highlight bloom makes bokeh, feathered at the region edge.
/// Web twin of the native mask pass's lens mode; the full
/// depth-layered engine is tools/lens_blur_tools.py.
Uint8List applyLensBlurRegionRgba(Uint8List rgba, int w, int h,
    {required bool oval,
    required double x,
    required double y,
    required double rw,
    required double rh,
    required int feather,
    required int strength}) {
  if (strength <= 0 || w < 3 || h < 3) return rgba;
  final double s = (strength / 100.0).clamp(0.0, 1.0).toDouble();
  final int rad = math.max(2, (math.min(w, h) * 0.06 * s).round());
  final int n = w * h;
  // Disc blur via two box passes on highlight-boosted planes:
  // bright points spread into discs instead of fading out.
  final List<Float64List> blurred = <Float64List>[];
  for (int c = 0; c < 3; c++) {
    final Float64List plane = Float64List(n);
    for (int i = 0; i < n; i++) {
      final double v = rgba[i * 4 + c] / 255.0;
      final double spec =
          ((v - 0.70) / 0.30).clamp(0.0, 1.0).toDouble();
      plane[i] = v * (1 + 3.9 * spec * spec);
    }
    // Three narrower box passes round the kernel (2026-12-25
    // v2): impulse corner/edge ratio 0.52 -> 0.41, diagonal
    // response closer to the axis response — bokeh reads as a
    // disc, not a rounded square.
    blurred.add(_boxBlurPlane(plane, w, h, (rad * 2 / 3).ceil(),
        passes: 3));
  }
  final double aspect = w / h;
  final double cx = (x + rw / 2) * aspect;
  final double cy = y + rh / 2;
  final double hx = rw / 2 * aspect;
  final double hy = rh / 2;
  final double featherDist =
      math.max(feather / 100.0, 0.001) * math.min(hx, hy);
  final double blendScale = 0.25 + 0.75 * s;
  final Uint8List out = Uint8List.fromList(rgba);
  for (int yy = 0; yy < h; yy++) {
    final double oy = h > 1 ? yy / (h - 1) : 0.0;
    for (int xx = 0; xx < w; xx++) {
      final double ox = w > 1 ? xx / (w - 1) : 0.0;
      final double px = ox * aspect;
      double sd;
      if (oval) {
        final double qx = (px - cx) / hx;
        final double qy = (oy - cy) / hy;
        sd = (math.sqrt(qx * qx + qy * qy) - 1.0) * math.min(hx, hy);
      } else {
        final double qx = (px - cx).abs() - hx;
        final double qy = (oy - cy).abs() - hy;
        sd = math.sqrt(math.max(qx, 0.0) * math.max(qx, 0.0) +
                math.max(qy, 0.0) * math.max(qy, 0.0)) +
            math.min(math.max(qx, qy), 0.0);
      }
      // Lens mode inverts the mask weight: sharp inside the
      // region, blurred outside it.
      final double t =
          ((sd + featherDist) / (2 * featherDist)).clamp(0.0, 1.0).toDouble();
      final double weight = t * t * (3 - 2 * t);
      if (weight <= 0) continue;
      final int i = yy * w + xx;
      final double amt = weight * blendScale;
      for (int c = 0; c < 3; c++) {
        final int o = i * 4 + c;
        final double v = rgba[o] / 255.0;
        final double b = blurred[c][i].clamp(0.0, 1.0).toDouble();
        out[o] = ((v + (b - v) * amt).clamp(0.0, 1.0) * 255).round();
      }
    }
  }
  return out;
}

/// WB eyedropper (2026-12-25): a tapped neutral sample (sRGB
/// 0..1) -> Temperature/Tint slider values that neutralise it,
/// projected through the same ratio-gain inversion as
/// continuityCorrectionGrade. Returns null with [reason] set when
/// the sample cannot carry the illuminant — clipped highlights
/// have lost their channel ratios and near-black is noise; the
/// old toolbox eyedropper accepted both. Twin of
/// white_balance_tools.py eyedropper_wb's validation.
({int temperature, int tint, String? reason}) wbEyedropperTempTint(
    double r, double g, double b) {
  final double mx = math.max(r, math.max(g, b));
  if (mx > 0.985) {
    return (
      temperature: 0,
      tint: 0,
      reason: 'That spot is clipped white. Tap a grey or '
          'off-white area that still has detail.'
    );
  }
  double lin(double v) => v <= 0.04045
      ? v / 12.92
      : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  final double lr = lin(r), lg = lin(g), lb = lin(b);
  final double luma = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb;
  if (luma < 0.01) {
    return (
      temperature: 0,
      tint: 0,
      reason: 'That spot is too dark. Tap a brighter neutral area.'
    );
  }
  // Gains that neutralise the sample, overall scale divided out.
  double gr = lg / math.max(lr, 1e-4);
  double gg = 1.0;
  double gb = lg / math.max(lb, 1e-4);
  final double mean = (gr + gg + gb) / 3.0;
  gr /= mean;
  gg /= mean;
  gb /= mean;
  double clampSlider(double v) =>
      v < -100.0 ? -100.0 : (v > 100.0 ? 100.0 : v);
  final ({double temperature, double tint}) proj =
      projectTempTint(gr, gg, gb);
  final double temperature = proj.temperature;
  final double tint = proj.tint;
  return (
    temperature: clampSlider(temperature * 100).round(),
    tint: clampSlider(tint * 100).round(),
    reason: null
  );
}
