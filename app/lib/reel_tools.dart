/// Reel tools Dart twin (2026-12-22): Slit Golden Light,
/// Aura Sunset, Karaoke Glow Lyric. Pure RGBA pixel math,
/// twin of tools/light_strip_tools.py (slit), aura_sunset_
/// tools.py, karaoke_glow_tools.py. No Flutter imports so
/// unit tests run anywhere; main.dart bakes stills through
/// these and inserts real layers (photo image layer / video
/// overlay / karaoke text items). Reel defaults exact.
library;

import 'dart:math' as math;
import 'dart:typed_data';

double _clamp01(double v) => v.clamp(0.0, 1.0).toDouble();
double _smooth(double a, double b, double x) {
  final double t = _clamp01((x - a) / (b - a));
  return t * t * (3 - 2 * t);
}

/// Photoshop Color Burn per channel, 0..1.
double colorBurnChannel(double base, double blend) =>
    _clamp01(1 - (1 - _clamp01(base)) / math.max(blend, 1e-6));

double softLightChannel(double base, double blend) {
  final double b = _clamp01(base), s = _clamp01(blend);
  return _clamp01((1 - 2 * s) * b * b + 2 * s * b);
}

class SlitParams {
  const SlitParams({
    this.exposure = -5.68, // reel exact
    this.featherFrac = 50.7 / 1100, // 50.7px on reel canvas
    this.opacity = 0.55,
    this.blurFrac = 45.6 / 1100,
    this.centerX = 0.52,
    this.widthFrac = 0.16,
    this.improved = false,
  });
  final double exposure, featherFrac, opacity, blurFrac, centerX, widthFrac;
  final bool improved;
  static const SlitParams reel = SlitParams();
  static const SlitParams v2 = SlitParams(
      exposure: -3.4, opacity: 0.38, widthFrac: 0.20, improved: true);
}

/// Slit golden light on RGBA8888 in place copy. Jagged/contour
/// strip profile analytic (width varies with y, centre drift),
/// exposure darkens outside, orange burn/soft glow inside.
Uint8List slitGoldenLightRgba(Uint8List rgba, int w, int h,
    [SlitParams p = SlitParams.reel]) {
  final Uint8List out = Uint8List.fromList(rgba);
  final double gain = math.pow(2.0, p.exposure).toDouble();
  const List<double> orange = <double>[1.0, 150 / 255, 25 / 255];
  const List<double> amber = <double>[1.0, 172 / 255, 64 / 255];
  for (int y = 0; y < h; y++) {
    final double u = h <= 1 ? 0 : y / (h - 1);
    // contour width: wider brow/cheek, nose pinch, tapered ends
    final double widthProf = p.improved
        ? (0.55 +
            0.65 * math.pow(math.sin(math.pi * (u * 1.08).clamp(0, 1)), 1.2) -
            0.25 * math.exp(-math.pow((u - 0.55) / 0.10, 2)))
        : 1.0;
    final double half = p.widthFrac * widthProf / 2;
    final double cx = p.centerX +
        (p.improved ? math.sin(u * math.pi * 1.3) * 0.012 : 0) +
        0.008 * math.sin(u * 40); // jagged edge
    for (int x = 0; x < w; x++) {
      final double dx = (x / w - cx).abs();
      // multi-scale feather: crisp core + soft spill
      final double core = 1 - _smooth(half, half + p.featherFrac * 0.18, dx);
      final double spill = 1 - _smooth(half, half + p.featherFrac, dx);
      final double prof =
          p.improved ? _clamp01(0.88 * core + 0.35 * spill) : spill;
      final int i = (y * w + x) * 4;
      final double fall = 1 - prof;
      for (int c = 0; c < 3; c++) {
        final double base = rgba[i + c] / 255.0;
        final double lin = math.pow(base, 2.2).toDouble();
        double darkLin = lin * (1 - fall + fall * gain);
        if (p.improved) darkLin += 0.35 * 0.045 * fall * (1 - darkLin);
        double v = math.pow(_clamp01(darkLin), 1 / 2.2).toDouble();
        final double oc = p.improved ? amber[c] : orange[c];
        final double glow = p.improved
            ? 0.45 * colorBurnChannel(v, oc) +
                0.55 * softLightChannel(v, oc)
            : colorBurnChannel(v, oc);
        final double alpha = prof * p.opacity;
        v = v * (1 - alpha) + glow * alpha;
        out[i + c] = (_clamp01(v) * 255).round();
      }
    }
  }
  return out;
}

class AuraParams {
  const AuraParams({
    this.discFrac = 0.72, // disc diameter / canvas width, reel
    this.blurFrac = 0.11, // 124px @1150
    this.fill = 0.55, // top Color layer fill
    this.centerX = 0.5,
    this.centerY = 0.38,
  });
  final double discFrac, blurFrac, fill, centerX, centerY;
  static const AuraParams reel = AuraParams();
}

/// Aura sunset: red disc + blurred aura behind subject zone,
/// top overfill Color blend (hue/sat of red, base luminance)
/// at fill 55%. Subject protection: centre ellipse of the
/// original is kept (stand-in until Finder alpha is passed;
/// panel states this limit plainly).
Uint8List auraSunsetRgba(Uint8List rgba, int w, int h,
    [AuraParams p = AuraParams.reel]) {
  final Uint8List out = Uint8List.fromList(rgba);
  const List<double> red = <double>[237 / 255, 28 / 255, 36 / 255];
  final double discR = p.discFrac * w / 2;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final double dx = x - p.centerX * w, dy = y - p.centerY * h;
      final double dist = math.sqrt(dx * dx + dy * dy);
      final double disc = 1 - _smooth(discR - 2, discR + 2, dist);
      final double aura =
          math.exp(-math.pow(math.max(0, dist - discR) / (p.blurFrac * w), 2));
      // subject zone (head/shoulders ellipse) protected
      final double sx = dx / (0.30 * w), sy = (y - 0.55 * h) / (0.48 * h);
      final double subject = 1 - _smooth(0.8, 1.0, math.sqrt(sx * sx + sy * sy));
      final int i = (y * w + x) * 4;
      final double lum = (0.2126 * rgba[i] + 0.7152 * rgba[i + 1] +
              0.0722 * rgba[i + 2]) /
          255.0;
      for (int c = 0; c < 3; c++) {
        double v = rgba[i + c] / 255.0;
        // disc + aura behind subject
        final double behind = _clamp01(disc + 0.75 * aura) * (1 - subject);
        v = v * (1 - behind) + red[c] * behind;
        // top Color blend: red hue/sat at base luminance, fill
        final double colorV = _clamp01(red[c] * (0.35 + lum));
        v = v * (1 - p.fill * 0.55) + colorV * p.fill * 0.55;
        // subject restored on top (cutout layer)
        final double orig = rgba[i + c] / 255.0;
        v = v * (1 - subject * 0.85) + orig * subject * 0.85;
        out[i + c] = (_clamp01(v) * 255).round();
      }
    }
  }
  return out;
}

/// Karaoke glow: word append schedule + glow growth.
/// Returns (visibleText, glowRadiusFrac, glowOpacity) at
/// [wordIndex] (0-based, words shown = wordIndex+1).
({String text, double glowRadius, double glowOpacity}) karaokeFrame(
    String phrase, int wordIndex) {
  final List<String> words =
      phrase.trim().toLowerCase().split(RegExp(r'\s+'))
        ..removeWhere((String s) => s.isEmpty);
  if (words.isEmpty) return (text: '', glowRadius: 0.18, glowOpacity: 0.2);
  final int n = (wordIndex + 1).clamp(1, words.length).toInt();
  return (
    text: words.take(n).join(' '),
    glowRadius: 0.18 + 0.14 * n,
    glowOpacity: _clamp01(0.2 + 0.8 * n / words.length),
  );
}

const int kKaraokeGlowArgb = 0xFFC6F542; // chartreuse, reel
const double kKaraokeAnchorX = 0.08;
const double kKaraokeAnchorY = 0.42;

/// Passport Head Straighten (reel exact): Select Subject cutout,
/// forehead-pin Puppet Warp (rigid head rotation about the neck
/// pivot, torso/chest anchors held = zero field below chest),
/// Solid Color violet #5F44D6 below subject. Dart twin of
/// tools/passport_straighten_tools.py. Subject matte here is a
/// head/shoulders ellipse stand-in until Finder alpha is passed
/// (panel states this); Python engine uses the real cutout.
class PassportParams {
  const PassportParams({
    this.tiltDeg = 9.0, // correction drag, + straightens left lean
    this.strength = 1.0,
    this.pivotX = 0.5,
    this.pivotY = 0.62, // neck pivot
    this.jawY = 0.56, // v2: 100% rigid at/above jaw
    this.collarY = 0.68, // v4: shoulder line, shoulders held
    this.chinShadow = 0.11, // v5 softer contact shadow
    this.plateExpand = 0.012, // v2 violet plate under edge
  });
  final double tiltDeg, strength, pivotX, pivotY;
  final double jawY, collarY, chinShadow, plateExpand;
  static const PassportParams reel = PassportParams();
}

const int kPassportVioletArgb = 0xFF5F44D6; // reel exact

double _subjectAlpha(double x, double y, int w, int h, double expand) {
  final double ex = (x - 0.5 * w) / ((0.46 + expand) * w);
  final double ey = (y - 0.54 * h) / ((0.56 + expand) * h);
  final double r = math.sqrt(ex * ex + ey * ey);
  // v2 hair soft (wide feather top) vs collar crisp (~1px)
  final double feather = y < 0.56 * h ? 0.035 : 0.012;
  double a = 1 - _smooth(1 - feather, 1.0, r);
  // v3 neck corridor + v4 shoulder trapezoid: neck and both
  // shoulders fully kept to the frame edge (were cut by the
  // ellipse matte); generous, soft 2px edge
  if (y >= 0.52 * h) {
    final double t = _clamp01((y - 0.52 * h) / (0.30 * h));
    final double half = (0.20 + 0.34 * t + expand) * w;
    final double d = (x - 0.5 * w).abs();
    a = math.max(a, 1 - _smooth(half - 2, half + 2, d));
  }
  // v5 alpha contrast curve: narrower violet-fringe band
  final double curved = _smooth(0.10, 0.90, a);
  a = a * 0.45 + curved * 0.55;
  return a;
}

Uint8List passportStraightenRgba(Uint8List rgba, int w, int h,
    [PassportParams p = PassportParams.reel]) {
  final Uint8List out = Uint8List(rgba.length);
  const List<int> violet = <int>[0x5F, 0x44, 0xD6];
  final double px = p.pivotX * w, py = p.pivotY * h;
  // v2 decontamination bg estimate: corner average
  final List<double> bg = <double>[0, 0, 0];
  for (final int j in <int>[0, (w - 1) * 4, ((h - 1) * w) * 4,
      ((h - 1) * w + w - 1) * 4]) {
    for (int ch = 0; ch < 3; ch++) { bg[ch] += rgba[j + ch] / 4; }
  }
  for (int y = 0; y < h; y++) {
    // v2 rigid head: weight 1 at/above jaw, 0 at/below collar
    final double headW =
        1 - _smooth(p.jawY * h, p.collarY * h, y.toDouble());
    final double ang = -p.tiltDeg * p.strength * headW * math.pi / 180;
    final double c = math.cos(ang), s = math.sin(ang);
    for (int x = 0; x < w; x++) {
      final int i = (y * w + x) * 4;
      // inverse rigid rotation about neck pivot (no stretch)
      final double dx = x - px, dy = y - py;
      final double sx = px + c * dx - s * dy;
      final double sy = py + s * dx + c * dy;
      // v2 ONE premultiplied bilinear resample (fg+alpha)
      final int x0 = sx.floor().clamp(0, w - 1).toInt();
      final int y0 = sy.floor().clamp(0, h - 1).toInt();
      final int x1 = math.min(x0 + 1, w - 1);
      final int y1 = math.min(y0 + 1, h - 1);
      final double fx = _clamp01(sx - x0), fy = _clamp01(sy - y0);
      double aSum = 0;
      final List<double> premult = <double>[0, 0, 0];
      for (final List<dynamic> t in <List<dynamic>>[
        <dynamic>[x0, y0, (1 - fx) * (1 - fy)],
        <dynamic>[x1, y0, fx * (1 - fy)],
        <dynamic>[x0, y1, (1 - fx) * fy],
        <dynamic>[x1, y1, fx * fy],
      ]) {
        final int tx = t[0] as int, ty = t[1] as int;
        final double tw = t[2] as double;
        final double a = _subjectAlpha(tx.toDouble(), ty.toDouble(), w, h, 0);
        final int j = (ty * w + tx) * 4;
        aSum += a * tw;
        for (int ch = 0; ch < 3; ch++) {
          // decontaminate edge: unmix corner-bg spill
          double fg = rgba[j + ch].toDouble();
          if (a > 0.02 && a < 0.98) {
            fg = ((fg - (1 - a) * bg[ch]) / math.max(a, 0.08))
                .clamp(0.0, 255.0).toDouble();
          }
          premult[ch] += fg * a * tw;
        }
      }
      // v2 violet plate expanded under edge: expanded footprint
      // is solid violet before subject composites over it
      final double plate =
          _subjectAlpha(x.toDouble(), y.toDouble(), w, h, p.plateExpand);
      // v2 chin contact shadow (subject below chin only)
      final double chinY = p.jawY * h;
      final double g = math.exp(-(math.pow((x - px) / (0.21 * w), 2) +
          math.pow((y - chinY - 0.05 * h) / (0.10 * h), 2)));
      final double shade = (p.tiltDeg * p.strength == 0 || y < chinY)
          ? 0
          : p.chinShadow * g * _clamp01(aSum);
      for (int ch = 0; ch < 3; ch++) {
        final double base = violet[ch] * plate + violet[ch] * (1 - plate);
        out[i + ch] =
            ((premult[ch] * (1 - shade) + base * (1 - aSum)))
                .round().clamp(0, 255).toInt();
      }
      out[i + 3] = 255;
    }
  }
  return out;
}

/// Dual Lighting (reel exact): B&W portrait, Gradient Fill 1
/// red #ff0000 Linear Angle 0 Scale 100 color-to-transparent
/// from the left, Gradient Fill 2 blue #0903fc Angle 180 from
/// the right, both Lighter Color 100%, grouped (pass-through,
/// applied in order). Dart twin of dual_lighting_tools.py.
class DualLightingParams {
  const DualLightingParams({
    this.opacity = 1.0, // both fills 100%
    this.scale = 100.0, // Gradient Fill Scale %
  });
  final double opacity, scale;
  static const DualLightingParams reel = DualLightingParams();
}

const int kDualRedArgb = 0xFFFF0000; // #ff0000 reel exact
const int kDualBlueArgb = 0xFF0903FC; // #0903fc reel exact

Uint8List dualLightingRgba(Uint8List rgba, int w, int h,
    [DualLightingParams p = DualLightingParams.reel]) {
  final Uint8List out = Uint8List.fromList(rgba);
  const List<List<int>> fills = <List<int>>[
    <int>[255, 0, 0], // Fill 1 red, angle 0, strong left
    <int>[9, 3, 252], // Fill 2 blue, angle 180, strong right
  ];
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int i = (y * w + x) * 4;
      // B&W base (Rec.601 luma)
      final double lum =
          0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
      final List<double> v = <double>[lum, lum, lum];
      final double t = w <= 1 ? 0 : x / (w - 1);
      for (int f = 0; f < 2; f++) {
        // color-to-transparent gradient alpha, scale 100 = full span
        final double along = f == 0 ? t : 1 - t;
        final double a =
            _clamp01(1 - along * 100 / math.max(p.scale, 1e-6)) *
                _clamp01(p.opacity);
        if (a <= 0) continue;
        // Lighter Color: whole colour with higher channel total
        final int blendTotal = fills[f][0] + fills[f][1] + fills[f][2];
        final double baseTotal = v[0] + v[1] + v[2];
        if (blendTotal > baseTotal) {
          for (int c = 0; c < 3; c++) {
            v[c] = v[c] * (1 - a) + fills[f][c] * a;
          }
        }
      }
      for (int c = 0; c < 3; c++) {
        out[i + c] = v[c].round().clamp(0, 255).toInt();
      }
      out[i + 3] = 255;
    }
  }
  return out;
}

/// Faded Photo Brighten (reel exact): duplicate layer, RGB
/// Curves lifted steep above diagonal with endpoints fixed
/// (0->0, 64->98, 128->170, 192->226, 255->255, monotone
/// cubic), then Hue/Saturation Master H0 S+33 L0. Dart twin
/// of tools/faded_photo_tools.py; Apply bakes a new layer,
/// original untouched (the duplicate).
class FadedParams {
  const FadedParams({
    this.hue = 0.0, // Master Hue, reel exact
    this.saturation = 33.0, // Master Saturation, reel exact
    this.lightness = 0.0, // Master Lightness, reel exact
  });
  final double hue, saturation, lightness;
  static const FadedParams reel = FadedParams();
}

const List<List<double>> kFadedCurvePoints = <List<double>>[
  <double>[0, 0], <double>[64, 98], <double>[128, 170],
  <double>[192, 226], <double>[255, 255],
];

/// v2 highlight-shoulder curve: roll-off to 250, no hard clip.
const List<List<double>> kFadedV2CurvePoints = <List<double>>[
  <double>[0, 0], <double>[32, 40], <double>[64, 92],
  <double>[128, 162], <double>[192, 214], <double>[224, 234],
  <double>[255, 250],
];

/// Monotone-cubic (PCHIP) Curves LUT, endpoints pinned.
List<double> fadedCurveLut([List<List<double>> points = kFadedCurvePoints]) {
  final List<double> xs = <double>[for (final p in points) p[0]];
  final List<double> ys = <double>[for (final p in points) p[1]];
  final int n = xs.length;
  final List<double> h = <double>[], d = <double>[], m =
      List<double>.filled(n, 0);
  for (int i = 0; i < n - 1; i++) {
    h.add(xs[i + 1] - xs[i]);
    d.add((ys[i + 1] - ys[i]) / h[i]);
  }
  m[0] = d[0];
  m[n - 1] = d[n - 2];
  for (int i = 1; i < n - 1; i++) {
    if (d[i - 1] * d[i] <= 0) {
      m[i] = 0;
    } else {
      final double w1 = 2 * h[i] + h[i - 1], w2 = h[i] + 2 * h[i - 1];
      m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i]);
    }
  }
  return List<double>.generate(256, (int x) {
    if (x == 0) return ys[0];
    if (x == 255) return ys[n - 1];
    int i = 0;
    while (i < n - 2 && x > xs[i + 1]) { i++; }
    final double t = (x - xs[i]) / h[i], t2 = t * t, t3 = t2 * t;
    final double v = (2 * t3 - 3 * t2 + 1) * ys[i] +
        (t3 - 2 * t2 + t) * h[i] * m[i] +
        (-2 * t3 + 3 * t2) * ys[i + 1] +
        (t3 - t2) * h[i] * m[i + 1];
    return v.clamp(0.0, 255.0).toDouble();
  });
}

Uint8List fadedPhotoBrightenRgba(Uint8List rgba, int w, int h,
    [FadedParams p = FadedParams.reel]) {
  final Uint8List out = Uint8List.fromList(rgba); // duplicate
  final List<double> lut = fadedCurveLut(kFadedV2CurvePoints);
  for (int i = 0; i < w * h; i++) {
    // 1) RGB Curves (v2 highlight shoulder)
    final List<double> v = <double>[
      lut[rgba[i * 4]] / 255, lut[rgba[i * 4 + 1]] / 255,
      lut[rgba[i * 4 + 2]] / 255,
    ];
    // 2) Hue/Saturation Master (HSL)
    final double mx = v.reduce(math.max), mn = v.reduce(math.min);
    double lum = (mx + mn) / 2;
    final double diff = mx - mn;
    double sat = diff == 0
        ? 0
        : (lum < 0.5 ? diff / math.max(mx + mn, 1e-9)
            : diff / math.max(2 - mx - mn, 1e-9));
    double hue = 0;
    if (diff > 1e-9) {
      if (mx == v[0]) {
        hue = (60 * ((v[1] - v[2]) / diff)) % 360;
      } else if (mx == v[1]) {
        hue = 60 * ((v[2] - v[0]) / diff) + 120;
      } else {
        hue = 60 * ((v[0] - v[1]) / diff) + 240;
      }
    }
    // v2 natural saturation: vibrance (saturated colours boosted
    // less) + skin-hue protection (~half boost on skin).
    double skin = 0;
    if (diff > 1e-9) {
      final double hueW = _clamp01(1 - (hue - 24).abs() / 22);
      final double satW = _clamp01((sat - 0.05) / 0.12) *
          _clamp01((0.75 - sat) / 0.2);
      final double lumW = _clamp01((lum - 0.18) / 0.15) *
          _clamp01((0.92 - lum) / 0.15);
      final double rbW =
          _clamp01(((v[0] - v[2]) * 255 - 8) / 40);
      skin = hueW * satW * lumW * rbW;
    }
    hue = (hue + p.hue) % 360;
    final double boost = (p.saturation / 100) *
        (1 - 0.75 * sat) * (1 - 0.55 * skin);
    sat = _clamp01(sat * (1 + boost));
    lum = _clamp01(lum + p.lightness / 100);
    final double c = (1 - (2 * lum - 1).abs()) * sat;
    final double hp = hue / 60;
    final double xx = c * (1 - (hp % 2 - 1).abs());
    final double mm = lum - c / 2;
    final List<double> rgb = hp < 1
        ? <double>[c, xx, 0]
        : hp < 2
            ? <double>[xx, c, 0]
            : hp < 3
                ? <double>[0, c, xx]
                : hp < 4
                    ? <double>[0, xx, c]
                    : hp < 5
                        ? <double>[xx, 0, c]
                        : <double>[c, 0, xx];
    // v2 warm-clean midtones + soft highlight shoulder.
    final List<double> px = <double>[
      for (int ch = 0; ch < 3; ch++) (rgb[ch] + mm) * 255,
    ];
    final double meanLum = (px[0] + px[1] + px[2]) / 3 / 255;
    final double warmW =
        math.pow(math.sin(math.pi * _clamp01(meanLum)), 1.5).toDouble();
    px[0] *= 1 + 0.025 * warmW;
    px[2] *= 1 - 0.035 * warmW;
    for (int ch = 0; ch < 3; ch++) {
      double val = px[ch];
      if (val > 232) {
        final double t = (val - 232) / 18;
        final double e = math.exp(2 * t);
        val = 232 + 23 * (e - 1) / (e + 1); // tanh shoulder
      }
      out[i * 4 + ch] = val.round().clamp(0, 253).toInt();
    }
    out[i * 4 + 3] = rgba[i * 4 + 3];
  }
  return out;
}
