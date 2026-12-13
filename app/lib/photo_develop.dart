import 'dart:math' as math;
import 'dart:typed_data';

import 'project.dart';

/// Safelight-template develop features (Sheroz, 2026-12-13:
/// "Look at this template we need these too") — Vydra's own
/// implementation, silver/blue design, features only.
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
