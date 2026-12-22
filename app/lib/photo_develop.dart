import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'project.dart';

/// Safelight-template develop features (Sheroz, 2026-12-13:
/// "Look at this template we need these too") — Vydra's own
/// implementation, white/blue design, features only.
///
/// A develop PROFILE is a real [GradeSettings] recipe applied
/// as a named adjustment layer ('Profile: Vivid' etc.), so it
/// renders in preview AND export through the same native
/// compositor as every other adjustment. The thumbnail
/// previews use a colour-matrix approximation of the same
/// recipe over the raw photo (fast, no native render per
/// thumb); the applied result is the real grade.

class DevelopProfile {
  const DevelopProfile(this.name, this.grade, this.thumbMatrix);
  final String name;
  final GradeSettings grade;

  /// 4x5 colour matrix approximating [grade] for thumbnails.
  final List<double> thumbMatrix;
}

/// Saturation/contrast/brightness colour matrix (row-major
/// 4x5, Flutter ColorFilter.matrix layout). [sat] 1 = neutral,
/// [con] 1 = neutral, [bright] in -1..1 added after.
List<double> _scbMatrix(double sat, double con, double bright) {
  const double lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final double s = sat;
  final double t = (1 - con) * 0.5 + bright;
  double m(int row, int col) {
    final double luma = col == 0 ? lr : (col == 1 ? lg : lb);
    final double base = (row == col ? s : 0) + (1 - s) * luma;
    return base * con;
  }

  return <double>[
    m(0, 0), m(0, 1), m(0, 2), 0, t * 255,
    m(1, 0), m(1, 1), m(1, 2), 0, t * 255,
    m(2, 0), m(2, 1), m(2, 2), 0, t * 255,
    0, 0, 0, 1, 0,
  ];
}

final List<DevelopProfile> kDevelopProfiles = <DevelopProfile>[
  DevelopProfile(
    'Standard',
    const GradeSettings(
        contrast: 5, saturation: 5, clarity: 10, sharpen: 10),
    _scbMatrix(1.05, 1.05, 0),
  ),
  DevelopProfile(
    'Vivid',
    const GradeSettings(
        contrast: 12,
        saturation: 28,
        vibrance: 20,
        clarity: 15,
        sharpen: 10),
    _scbMatrix(1.35, 1.12, 0),
  ),
  DevelopProfile(
    'Portrait',
    const GradeSettings(
        contrast: -5,
        saturation: -5,
        vibrance: 10,
        shadows: 15,
        highlights: -10,
        temperature: 5,
        sharpen: 5),
    _scbMatrix(0.95, 0.95, 0.03),
  ),
  DevelopProfile(
    'Landscape',
    const GradeSettings(
        contrast: 18,
        saturation: 22,
        vibrance: 25,
        clarity: 25,
        sharpen: 20,
        shadows: -5,
        highlights: -15),
    _scbMatrix(1.28, 1.18, -0.01),
  ),
];

/// Soft-proof approximation matrix: print-like gamut
/// compression — saturation pulled in, blacks lifted,
/// highlights compressed, a touch warm. This is an
/// APPROXIMATION for judging print dullness on screen, not
/// an ICC proof; the UI labels it as such.
final List<double> kProofMatrix = () {
  final List<double> m = _scbMatrix(0.82, 0.88, 0.045);
  // Warm shift: red up a little, blue down a little.
  m[4] += 6;
  m[14] -= 6;
  return m;
}();

/// RGB histogram + clipping fractions computed from raw RGBA
/// pixels (the rendered preview, downscaled by the decoder).
class PhotoHistogram {
  const PhotoHistogram({
    required this.r,
    required this.g,
    required this.b,
    required this.highlightClipPct,
    required this.shadowClipPct,
    required this.width,
    required this.height,
  });

  /// 256 bins each, normalised so the tallest bin = 1.
  final List<double> r;
  final List<double> g;
  final List<double> b;

  /// % of pixels with any channel >= 250 / <= 5.
  final double highlightClipPct;
  final double shadowClipPct;
  final int width;
  final int height;
}

PhotoHistogram computePhotoHistogram(
    Uint8List rgba, int width, int height) {
  final List<int> cr = List<int>.filled(256, 0);
  final List<int> cg = List<int>.filled(256, 0);
  final List<int> cb = List<int>.filled(256, 0);
  int hi = 0;
  int lo = 0;
  int n = 0;
  // Sample at most ~120k pixels; stride keeps it fast on
  // the F17 and the shape/clipping % stay honest.
  final int total = width * height;
  final int stride = math.max(1, total ~/ 120000);
  for (int i = 0; i < total; i += stride) {
    final int o = i * 4;
    if (o + 2 >= rgba.length) break;
    final int r = rgba[o];
    final int g = rgba[o + 1];
    final int b = rgba[o + 2];
    cr[r]++;
    cg[g]++;
    cb[b]++;
    if (r >= 250 || g >= 250 || b >= 250) hi++;
    if (r <= 5 && g <= 5 && b <= 5) lo++;
    n++;
  }
  int peak = 1;
  for (int i = 0; i < 256; i++) {
    peak = math.max(peak, math.max(cr[i], math.max(cg[i], cb[i])));
  }
  List<double> norm(List<int> c) =>
      c.map((int v) => v / peak).toList(growable: false);
  return PhotoHistogram(
    r: norm(cr),
    g: norm(cg),
    b: norm(cb),
    highlightClipPct: n == 0 ? 0 : hi * 100.0 / n,
    shadowClipPct: n == 0 ? 0 : lo * 100.0 / n,
    width: width,
    height: height,
  );
}

// ---------------------------------------------------------------------------
// Phase 1 (photo roadmap 2026-12-22): auto tone, film profiles,
// colour-grading wheel helpers, custom presets. Photo-only: this
// file is imported by the photo editor path; nothing here touches
// video/audio/design state. Own implementation, general helpers
// only, no copied branding.
// ---------------------------------------------------------------------------

/// Film-look profiles (own recipes on the real grade engine).
final List<DevelopProfile> kFilmProfiles = <DevelopProfile>[
  DevelopProfile(
    'Matte Film',
    const GradeSettings(
        contrast: -8, saturation: -18, vibrance: 6, fade: 45,
        grain: 28, grainSize: 35, vignette: -18, temperature: 6,
        wheels: <double>[0.10, 0.04, -0.06, 0, 0, 0, -0.04, 0.02, 0.08]),
    _scbMatrix(0.82, 0.90, 0.04),
  ),
  DevelopProfile(
    'Warm Film',
    const GradeSettings(
        contrast: 10, saturation: 8, vibrance: 14, fade: 22,
        grain: 20, temperature: 18, tint: 4, highlights: -12,
        wheels: <double>[0.08, 0.02, -0.08, 0.03, 0, -0.02, 0.10, 0.04, -0.06]),
    _scbMatrix(1.08, 1.08, 0.02),
  ),
  DevelopProfile(
    'Mono Film',
    const GradeSettings(
        contrast: 22, saturation: -100, clarity: 18, fade: 30,
        grain: 35, grainSize: 40, vignette: -25, blacks: -12,
        whites: 10),
    _scbMatrix(0.0, 1.20, 0.01),
  ),
];

/// Auto tone for a photo: RGBA pixels in, a starting grade out.
/// Heuristic (not AI): median luma toward 0.45 via exposure,
/// black/white points from p5/p95, contrast for narrow spread,
/// grey-world temperature/tint, vibrance for dull frames,
/// highlight/shadow rescue only when clipping is real.
GradeSettings photoAutoTone(Uint8List rgba, int width, int height) {
  final int total = width * height;
  if (total == 0 || rgba.length < 4) return const GradeSettings();
  final int stride = math.max(1, total ~/ 60000);
  final List<double> lumas = <double>[];
  double sr = 0, sg = 0, sb = 0, ssat = 0;
  int hi = 0, lo = 0, n = 0;
  for (int i = 0; i < total; i += stride) {
    final int o = i * 4;
    if (o + 2 >= rgba.length) break;
    final double r = rgba[o] / 255.0;
    final double g = rgba[o + 1] / 255.0;
    final double b = rgba[o + 2] / 255.0;
    final double l = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    lumas.add(l);
    sr += r; sg += g; sb += b;
    final double mx = math.max(r, math.max(g, b));
    final double mn = math.min(r, math.min(g, b));
    ssat += mx <= 0 ? 0 : (mx - mn) / mx;
    if (r >= 0.98 || g >= 0.98 || b >= 0.98) hi++;
    if (l <= 0.02) lo++;
    n++;
  }
  if (n == 0) return const GradeSettings();
  lumas.sort();
  double pct(double p) => lumas[((lumas.length - 1) * p).round()];
  final double median = pct(0.5), p5 = pct(0.05), p95 = pct(0.95);
  int clamp100(num v) => v.round().clamp(-100, 100).toInt();
  int exposure = 0;
  if (median > 1e-4) {
    final double stops =
        (0.85 * (math.log(0.45 / median) / math.ln2)).clamp(-2.0, 2.0);
    exposure = clamp100(stops * 50);
  }
  final double meanR = sr / n, meanG = sg / n, meanB = sb / n;
  return GradeSettings(
    exposure: exposure,
    contrast: clamp100(math.max(0.0, 0.62 - (p95 - p5)) * 55),
    highlights: hi / n > 0.02 ? -35 : 0,
    shadows: lo / n > 0.02 ? 30 : 0,
    whites: p95 < 0.90 ? clamp100((p95 - 0.94) * 300) : 0,
    blacks: p5 > 0.04 ? clamp100((0.02 - p5) * 300) : 0,
    vibrance: ssat / n < 0.22 ? 30 : 0,
    temperature: clamp100((meanB - meanR) * 112.5),
    tint: clamp100((meanG - 0.5 * (meanR + meanB)) * 150),
  );
}

/// Colour-grading wheel as hue+amount for one band
/// (0 shadows, 1 midtones, 2 highlights — split toning is
/// bands 0+2). Amount 0..100; hue degrees 0..360.
({double hue, double amount}) photoWheelHueAmount(
    GradeSettings grade, int band) {
  final double r = grade.wheelAt(band, 0);
  final double g = grade.wheelAt(band, 1);
  final double b = grade.wheelAt(band, 2);
  final double mag = math.sqrt(r * r + g * g + b * b);
  if (mag < 1e-6) return (hue: 210.0, amount: 0.0);
  // Project onto the hue circle (chroma plane).
  final double x = r - 0.5 * (g + b);
  final double y = 0.8660254 * (g - b);
  double hue = math.atan2(y, x) * 180.0 / math.pi;
  if (hue < 0) hue += 360.0;
  return (hue: hue, amount: (mag / 0.8165 * 100).clamp(0.0, 100.0));
}

/// Grade with one wheel band set from hue+amount. Neutral
/// (amount 0) writes exact zeros, so off stays bit-exact.
GradeSettings photoGradeWithWheel(
    GradeSettings grade, int band, double hue, double amount) {
  if (amount <= 0) return grade.withWheelTint(band, 0, 0, 0);
  final double a = (amount.clamp(0.0, 100.0) / 100.0) * 0.8165;
  final double h = hue * math.pi / 180.0;
  // Unit chroma direction for the hue, zero-sum so luma holds.
  final double r = a * math.cos(h);
  final double g = a * math.cos(h - 2.0943951);
  final double b = a * math.cos(h + 2.0943951);
  return grade.withWheelTint(band, r, g, b);
}

/// One user-saved photo preset: a name + the full grade.
/// Serialised as JSON text so the photo editor can keep its
/// own preset file, isolated from project/video state.
class PhotoPreset {
  const PhotoPreset(this.name, this.grade);
  final String name;
  final GradeSettings grade;

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'name': name, 'grade': grade.toJson()};

  static PhotoPreset? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? name = raw['name'];
    final Object? grade = raw['grade'];
    if (name is! String || name.trim().isEmpty) return null;
    return PhotoPreset(
      name.trim(),
      GradeSettings.fromJson(
          grade is Map ? Map<String, dynamic>.from(grade) : null),
    );
  }
}

/// Decode a preset list from JSON text; corrupt entries are
/// skipped, never thrown — a bad preset file must not break
/// the photo editor.
List<PhotoPreset> decodePhotoPresets(String? text) {
  if (text == null || text.trim().isEmpty) return const <PhotoPreset>[];
  try {
    final Object? raw = jsonDecode(text);
    if (raw is! List) return const <PhotoPreset>[];
    return <PhotoPreset>[
      for (final Object? e in raw)
        if (PhotoPreset.fromJson(e) != null) PhotoPreset.fromJson(e)!,
    ];
  } catch (_) {
    return const <PhotoPreset>[];
  }
}

String encodePhotoPresets(List<PhotoPreset> presets) =>
    jsonEncode(<Map<String, dynamic>>[
      for (final PhotoPreset p in presets) p.toJson(),
    ]);
