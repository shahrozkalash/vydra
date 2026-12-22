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
