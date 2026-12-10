import 'dart:math' as math;

/// Perspective Stretch / Vanishing Point maths (+87) — the
/// Dart twin of the native photo compositor's per-pixel pass
/// and of tools/warp_tools.py `perspective_stretch`.
///
/// The user pins a facade plane's four corners (TL, TR, BR,
/// BL, canvas fractions). Plane coordinates: u 0 = left edge
/// to 1 = right edge, v 0 = bottom edge to 1 = top edge. A
/// homography H maps plane to canvas through BL=(0,0),
/// BR=(1,0), TR=(1,1), TL=(0,1). Extending by e plane
/// heights grows the quad to v in [0, 1+e]; each output
/// pixel inverse-maps to (u, v) and samples the source at
/// H(u, v_s), where v_s = v/(1+e) in stretch mode (the
/// whole facade texture stretches, bottom fixed) or the
/// mirrored tile t = v mod 2, v_s = t <= 1 ? t : 2 - t in
/// repeat mode (floors repeat seamlessly, mirrored at each
/// join). Because the mapping goes through the homography,
/// window spacing compresses with distance exactly as the
/// original perspective dictates — a plain vertical stretch
/// cannot do that.
///
/// Feather alpha ramps inside the extended quad by plane
/// distance to the side/top edges:
/// d = min(u, 1-u, 1+e-v), alpha = smoothstep(0, feather *
/// 0.08, d). Alpha is exactly 0 outside the extended quad,
/// so surrounding pixels are byte-identical.
///
/// The native Kotlin pass renders preview and export; this
/// twin drives the stage handles (extended-top position,
/// top-edge drag) and exists so the maths is cross-checkable
/// against the Python engine on sampled points.

/// A 3x3 homography as 9 row-major doubles.
typedef Homography = List<double>;

/// Solves the plane->canvas homography for [corners] (flat
/// canvas fractions [tlx, tly, trx, try, brx, bry, blx, bly]).
/// Returns null for a degenerate quad.
Homography? vanishHomography(List<double> corners) {
  if (corners.length < 8) return null;
  // Plane points for BL, BR, TR, TL.
  const List<List<double>> plane = <List<double>>[
    <double>[0, 0],
    <double>[1, 0],
    <double>[1, 1],
    <double>[0, 1],
  ];
  final List<List<double>> img = <List<double>>[
    <double>[corners[6], corners[7]], // BL
    <double>[corners[4], corners[5]], // BR
    <double>[corners[2], corners[3]], // TR
    <double>[corners[0], corners[1]], // TL
  ];
  // DLT: unknowns h0..h7 with h8 = 1.
  final List<List<double>> a = <List<double>>[];
  final List<double> b = <double>[];
  for (int i = 0; i < 4; i++) {
    final double u = plane[i][0];
    final double v = plane[i][1];
    final double x = img[i][0];
    final double y = img[i][1];
    a.add(<double>[u, v, 1, 0, 0, 0, -x * u, -x * v]);
    b.add(x);
    a.add(<double>[0, 0, 0, u, v, 1, -y * u, -y * v]);
    b.add(y);
  }
  final List<double>? h = _solveLinear(a, b);
  if (h == null) return null;
  return <double>[h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], 1.0];
}

/// Gaussian elimination with partial pivoting; null when
/// (near-)singular.
List<double>? _solveLinear(List<List<double>> aIn, List<double> bIn) {
  final int n = bIn.length;
  final List<List<double>> a =
      aIn.map((List<double> row) => List<double>.of(row)).toList();
  final List<double> b = List<double>.of(bIn);
  for (int col = 0; col < n; col++) {
    int pivot = col;
    double best = a[col][col].abs();
    for (int r = col + 1; r < n; r++) {
      final double v = a[r][col].abs();
      if (v > best) {
        best = v;
        pivot = r;
      }
    }
    if (best < 1e-12) return null;
    if (pivot != col) {
      final List<double> tmpRow = a[col];
      a[col] = a[pivot];
      a[pivot] = tmpRow;
      final double tmpB = b[col];
      b[col] = b[pivot];
      b[pivot] = tmpB;
    }
    for (int r = col + 1; r < n; r++) {
      final double f = a[r][col] / a[col][col];
      if (f == 0) continue;
      for (int c = col; c < n; c++) {
        a[r][c] -= f * a[col][c];
      }
      b[r] -= f * b[col];
    }
  }
  final List<double> x = List<double>.filled(n, 0.0);
  for (int r = n - 1; r >= 0; r--) {
    double s = b[r];
    for (int c = r + 1; c < n; c++) {
      s -= a[r][c] * x[c];
    }
    x[r] = s / a[r][r];
  }
  return x;
}

/// Inverts a 3x3 homography; null when singular.
Homography? vanishInvert(Homography h) {
  final double a = h[0], b = h[1], c = h[2];
  final double d = h[3], e = h[4], f = h[5];
  final double g = h[6], i2 = h[7], k = h[8];
  final double det = a * (e * k - f * i2) -
      b * (d * k - f * g) +
      c * (d * i2 - e * g);
  if (det.abs() < 1e-15) return null;
  final double s = 1.0 / det;
  return <double>[
    (e * k - f * i2) * s,
    (c * i2 - b * k) * s,
    (b * f - c * e) * s,
    (f * g - d * k) * s,
    (a * k - c * g) * s,
    (c * d - a * f) * s,
    (d * i2 - e * g) * s,
    (b * g - a * i2) * s,
    (a * e - b * d) * s,
  ];
}

/// Maps a point through [h]; returns (x, y) or null when the
/// point lands on the horizon line.
(double, double)? vanishMap(Homography h, double x, double y) {
  final double w = h[6] * x + h[7] * y + h[8];
  if (w.abs() < 1e-12) return null;
  return (
    (h[0] * x + h[1] * y + h[2]) / w,
    (h[3] * x + h[4] * y + h[5]) / w,
  );
}

/// Source plane v for output plane [v] under [extension] and
/// [mode] ('stretch' | 'repeat').
double vanishSourceV(double v, double extension, String mode) {
  if (mode == 'stretch') {
    return v / (1.0 + extension);
  }
  final double t = v % 2.0;
  return t <= 1.0 ? t : 2.0 - t;
}

/// Feather alpha at plane ([u], [v]): smoothstep over the
/// plane distance to the side/top edges of the extended
/// quad. Exactly 0 outside it.
double vanishAlpha(
  double u,
  double v,
  double extension,
  double feather,
) {
  if (u < 0 || u > 1 || v < 0 || v > 1 + extension) return 0.0;
  final double width = feather * 0.08;
  if (width <= 0) return 1.0;
  final double d = math.min(u, math.min(1 - u, 1 + extension - v));
  final double t = (d / width).clamp(0.0, 1.0).toDouble();
  return t * t * (3 - 2 * t);
}
