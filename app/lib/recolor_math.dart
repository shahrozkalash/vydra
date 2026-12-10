import 'dart:math' as math;

import 'photo_layers.dart';

/// Recolour + Blend If maths (+86, the lipstick round) — the
/// Dart twin of the native photo compositor's per-pixel pass,
/// and a faithful port of tools/recolor_tools.py v3's core
/// (see that module's docstring for the design: contrast-
/// neutral additive luminance, saturation targeting with no
/// floor, tanh gamut shoulder on chroma only). The native
/// Kotlin pass is the one that renders preview and export;
/// this twin exists so the maths is cross-checkable against
/// the Python engine on a colour grid (the +86 verification
/// note records the numbers), exactly as grade_lut.dart twins
/// the qualifier.

double _clamp01(double v) => v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);

double _luma(double r, double g, double b) =>
    0.2126 * r + 0.7152 * g + 0.0722 * b;

/// RGB (0..1) -> HSV (hue degrees, saturation, value) —
/// recolor_tools.py's rgb_to_hsv.
(double, double, double) _rgbToHsv(double r, double g, double b) {
  final double mx = math.max(r, math.max(g, b));
  final double mn = math.min(r, math.min(g, b));
  final double d = mx - mn;
  double h = 0.0;
  if (d > 1e-12) {
    if (mx == r) {
      h = (60.0 * ((g - b) / d) + 360.0) % 360.0;
    } else if (mx == g) {
      h = 60.0 * ((b - r) / d) + 120.0;
    } else {
      h = 60.0 * ((r - g) / d) + 240.0;
    }
  }
  final double s = mx > 1e-12 ? d / math.max(mx, 1e-12) : 0.0;
  return (h, s, mx);
}

/// HSV (hue degrees, saturation, value) -> RGB (0..1) —
/// recolor_tools.py's hsv_to_rgb.
(double, double, double) _hsvToRgb(double hDeg, double s, double v) {
  final double h = (hDeg % 360.0) / 60.0;
  final int i = h.floor() % 6;
  final double f = h - h.floor();
  final double p = v * (1.0 - s);
  final double q = v * (1.0 - s * f);
  final double t = v * (1.0 - s * (1.0 - f));
  return switch (i) {
    0 => (v, t, p),
    1 => (q, v, p),
    2 => (p, v, t),
    3 => (p, q, v),
    4 => (t, p, v),
    _ => (v, p, q),
  };
}

/// Soft-walls a luminance deviation around [base] —
/// recolor_tools.py's _squash_deviation: identity until the
/// result nears the gamut walls (0 / [cap]), tanh shoulder
/// beyond, so local contrast passes at ~1.0x.
double _squashDeviation(double dev, double base, double cap) {
  final double hi = math.max(cap - base, 0.01);
  final double lo = math.max(base, 0.01);
  final double kneeHi = 0.8 * hi;
  final double kneeLo = 0.8 * lo;
  if (dev > kneeHi) {
    final double x = (dev - kneeHi) / (hi - kneeHi);
    return kneeHi + (hi - kneeHi) * _tanh(x);
  }
  if (dev < -kneeLo) {
    final double x = (-dev - kneeLo) / (lo - kneeLo);
    return -(kneeLo + (lo - kneeLo) * _tanh(x));
  }
  return dev;
}

double _tanh(double x) {
  final double e = math.exp(2.0 * x);
  return (e - 1.0) / (e + 1.0);
}

/// One pixel through the Recolour dye. [refLum] is the masked
/// object's median luminance and [refSat] its reference
/// saturation (median HSV saturation of clearly-coloured
/// masked pixels, S >= 0.25, falling back to the masked
/// median) — both measured by the compositor over the mask,
/// exactly as recolor_object measures them. Returns the dyed
/// colour plus the highlight-preservation weight factor: the
/// final blend is maskAlpha * strength * weightFactor, and
/// out = original*(1-blend) + dyed*blend.
({double r, double g, double b, double weightFactor}) recolourPixel(
  double r,
  double g,
  double b,
  RecolourSettings s,
  double refLum,
  double refSat,
) {
  // Target colour, saturation-scaled (recolor_object's head).
  double tr = ((s.colorArgb >> 16) & 0xFF) / 255.0;
  double tg = ((s.colorArgb >> 8) & 0xFF) / 255.0;
  double tb = (s.colorArgb & 0xFF) / 255.0;
  if ((s.saturationScale - 1.0).abs() > 1e-9) {
    final (double th, double ts, double tv) = _rgbToHsv(tr, tg, tb);
    (tr, tg, tb) =
        _hsvToRgb(th, _clamp01(ts * s.saturationScale), tv);
  }

  final double lum = _luma(r, g, b);
  final double ref = refLum < 1e-4 ? 1e-4 : refLum;
  final double dev = (s.gamma - 1.0).abs() > 1e-9
      ? ref *
          (math.pow(math.max(lum, 0.0) / ref, 1.0 / s.gamma)
                  .toDouble() -
              1.0)
      : lum - ref;
  const double cap = 0.99; // soft_clip_cap
  const double kneeParam = 0.90; // soft_clip_knee
  final double targetLum = _luma(tr, tg, tb);
  final double lumOut =
      targetLum + _squashDeviation(dev, targetLum, cap);

  final double satOrig = _rgbToHsv(r, g, b).$2;
  final double sTarget = _rgbToHsv(tr, tg, tb).$2;
  final double chR = tr - targetLum;
  final double chG = tg - targetLum;
  final double chB = tb - targetLum;
  final double chMax = math.max(chR, math.max(chG, chB));
  final double chMin = math.min(chR, math.min(chG, chB));
  final double chRange = chMax - chMin;
  double chromaR = 0.0, chromaG = 0.0, chromaB = 0.0;
  if (sTarget >= 1e-6 && chRange >= 1e-9) {
    final double sDes;
    if (refSat < 0.05) {
      sDes = sTarget;
    } else {
      final double exponent = 1.0 + s.saturationMatch;
      final double ratio =
          (satOrig / refSat).clamp(0.0, 1.6).toDouble();
      sDes = (sTarget * math.pow(ratio, exponent).toDouble())
          .clamp(0.0, 0.98)
          .toDouble();
    }
    final double denom = chRange - sDes * chMax;
    final double k = denom > 1e-9
        ? sDes * math.max(lumOut, 0.0) / math.max(denom, 1e-9)
        : 0.0;
    chromaR = chR * k;
    chromaG = chG * k;
    chromaB = chB * k;
  }

  // Soft gamut shoulder + floor guard: compress chroma only.
  final double tmax = math.max(tr, math.max(tg, tb));
  final double knee =
      tmax > 1e-6 ? math.min(kneeParam, tmax) : kneeParam;
  final double chromaTop =
      math.max(chromaR, math.max(chromaG, chromaB));
  final double chromaBot =
      math.min(chromaR, math.min(chromaG, chromaB));
  double scale = 1.0;
  final double top = lumOut + chromaTop;
  if (top > knee) {
    final double shaped =
        knee + (cap - knee) * _tanh((top - knee) / (cap - knee));
    final double denom = math.max(top - lumOut, 1e-9);
    scale = ((shaped - lumOut) / denom).clamp(0.0, 1.0).toDouble();
  }
  final double bot = lumOut + chromaBot;
  if (bot < 0.0) {
    final double denom = math.max(lumOut - bot, 1e-9);
    scale = math.min(
        scale, (lumOut / denom).clamp(0.0, 1.0).toDouble());
  }

  // Highlight preservation: near-white, low-saturation pixels
  // (gloss, teeth) resist the dye.
  double weightFactor = 1.0;
  if (s.preserveHighlights > 0.0) {
    final double bright =
        _clamp01((lum - ref) / math.max(1.0 - ref, 1e-6));
    final double colourless = _clamp01((0.18 - satOrig) / 0.18);
    weightFactor =
        1.0 - s.preserveHighlights * bright * colourless;
  }

  return (
    r: lumOut + chromaR * scale,
    g: lumOut + chromaG * scale,
    b: lumOut + chromaB * scale,
    weightFactor: weightFactor,
  );
}

double _smoothstep01(double t) {
  final double tc = _clamp01(t);
  return tc * tc * (3.0 - 2.0 * tc);
}

/// One Blend If gate: weight 1 between the black and white
/// points, smoothstep-ramping across each point's split
/// feather ([point - feather/2, point + feather/2]).
/// Feather 0 is Photoshop's unsplit slider — a hard step.
double blendIfGate(
  double luma,
  double black,
  double blackFeather,
  double white,
  double whiteFeather,
) {
  final double up = blackFeather <= 1e-9
      ? (luma >= black ? 1.0 : 0.0)
      : _smoothstep01(
          (luma - (black - blackFeather / 2)) / blackFeather);
  final double down = whiteFeather <= 1e-9
      ? (luma <= white ? 1.0 : 0.0)
      : 1.0 -
          _smoothstep01(
              (luma - (white - whiteFeather / 2)) / whiteFeather);
  return up * down;
}

/// The full Blend If weight for one pixel: This Layer gate on
/// [thisLuma] times Underlying Layer gate on [underLuma].
/// Default settings return exactly 1.0 for every luma.
double blendIfWeight(
    BlendIfSettings s, double thisLuma, double underLuma) {
  return blendIfGate(thisLuma, s.thisBlack, s.thisBlackFeather,
          s.thisWhite, s.thisWhiteFeather) *
      blendIfGate(underLuma, s.underBlack, s.underBlackFeather,
          s.underWhite, s.underWhiteFeather);
}
