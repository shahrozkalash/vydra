import 'dart:math' as math;

import 'photo_layers.dart';

/// Warp maths (+96) — the Dart twin of the native photo
/// compositor's warp pass and of tools/warp_tools.py
/// `grid_warp` / `puppet_warp`.
///
/// Coordinates: settings carry canvas fractions; pixel
/// coordinates run 0..width-1 / 0..height-1, so a fraction
/// multiplies by (width - 1) / (height - 1) — the identity
/// grid's edge points sit exactly on the edge pixels, as in
/// the Python engine's regular_grid.
///
/// GRID: each control point carries a displacement
/// (destination minus identity position); the dense field is
/// the per-cell bilinear interpolation of those
/// displacements. Rendering (native) inverts the field with
/// three fixed-point iterations p = q - D(p), seeded
/// p = q - D(q).
///
/// PUPPET: Moving Least Squares with the rigid kernel
/// (Schaefer et al. 2006), alpha = 1: weights
/// 1 / max(|v - p_i|^2, 1e-12), weighted centroids p*/q*,
/// a = sum w conj(p_i - p*) (q_i - q*) /
///     sum w |p_i - p*|^2,
/// f(v) = q* + (a / |a|) (v - p*), degrading to the
/// centroid translation when a is degenerate. The native
/// pass multiplies the field by the mask-interior weight
/// (0 outside the mask, ramping to 1 over the feather), so
/// outside-mask pixels are byte-identical; that weight is a
/// raster quantity and lives natively — [warpPuppetFieldAt]
/// is the unweighted MLS field.
///
/// The native Kotlin pass renders preview and export; this
/// twin exists so the field maths is cross-checkable against
/// the Python engine on sampled points, and so the stage
/// (density resampling) reasons in the same units.

/// The identity control grid for [rows] x [cols], flat
/// canvas fractions, row-major.
List<double> warpIdentityPoints(int rows, int cols) {
  return <double>[
    for (int r = 0; r < rows; r++)
      for (int c = 0; c < cols; c++) ...<double>[
        cols <= 1 ? 0.0 : c / (cols - 1),
        rows <= 1 ? 0.0 : r / (rows - 1),
      ],
  ];
}

/// Control displacements in pixels, flat [dx, dy, ...]:
/// destination minus identity, fractions scaled by
/// (width - 1) / (height - 1).
List<double> warpControlDisplacements(
  WarpSettings settings,
  double width,
  double height,
) {
  final List<double> pts = settings.effectivePoints;
  final List<double> identity =
      warpIdentityPoints(settings.rows, settings.cols);
  return <double>[
    for (int i = 0; i + 1 < pts.length; i += 2) ...<double>[
      (pts[i] - identity[i]) * (width - 1),
      (pts[i + 1] - identity[i + 1]) * (height - 1),
    ],
  ];
}

/// Grid displacement (pixels) at source pixel ([px], [py])
/// of a [width] x [height] canvas: bilinear interpolation
/// of the control displacements, the Python engine's
/// _grid_displacement_field at that pixel.
List<double> warpGridFieldAt(
  double px,
  double py,
  double width,
  double height,
  WarpSettings settings,
) {
  final int rows = settings.rows;
  final int cols = settings.cols;
  final List<double> disp =
      warpControlDisplacements(settings, width, height);
  final double fx =
      (px * (cols - 1) / math.max(1.0, width - 1)).clamp(0.0, cols - 1.0).toDouble();
  final double fy =
      (py * (rows - 1) / math.max(1.0, height - 1)).clamp(0.0, rows - 1.0).toDouble();
  final int x0 = fx.floor();
  final int y0 = fy.floor();
  final int x1 = math.min(x0 + 1, cols - 1);
  final int y1 = math.min(y0 + 1, rows - 1);
  final double tx = fx - x0;
  final double ty = fy - y0;
  double sample(int component) {
    double at(int r, int c) => disp[(r * cols + c) * 2 + component];
    final double top = at(y0, x0) * (1 - tx) + at(y0, x1) * tx;
    final double bot = at(y1, x0) * (1 - tx) + at(y1, x1) * tx;
    return top * (1 - ty) + bot * ty;
  }

  return <double>[sample(0), sample(1)];
}

/// Puppet MLS-rigid displacement (pixels, unweighted by the
/// mask interior) at source pixel ([px], [py]) of a
/// [width] x [height] canvas. Pins are canvas fractions
/// scaled by (width - 1) / (height - 1). No pins = zero.
List<double> warpPuppetFieldAt(
  double px,
  double py,
  double width,
  double height,
  WarpSettings settings,
) {
  final List<double> pins = settings.pins;
  final int n = pins.length ~/ 4;
  if (n == 0) return const <double>[0.0, 0.0];
  final List<double> fromX = <double>[];
  final List<double> fromY = <double>[];
  final List<double> toX = <double>[];
  final List<double> toY = <double>[];
  for (int i = 0; i < n; i++) {
    fromX.add(pins[i * 4] * (width - 1));
    fromY.add(pins[i * 4 + 1] * (height - 1));
    toX.add(pins[i * 4 + 2] * (width - 1));
    toY.add(pins[i * 4 + 3] * (height - 1));
  }
  final List<double> wts = <double>[];
  double wsum = 0.0;
  double pStarX = 0.0;
  double pStarY = 0.0;
  double qStarX = 0.0;
  double qStarY = 0.0;
  for (int i = 0; i < n; i++) {
    final double dx = px - fromX[i];
    final double dy = py - fromY[i];
    final double w = 1.0 / math.max(dx * dx + dy * dy, 1e-12);
    wts.add(w);
    wsum += w;
    pStarX += w * fromX[i];
    pStarY += w * fromY[i];
    qStarX += w * toX[i];
    qStarY += w * toY[i];
  }
  pStarX /= wsum;
  pStarY /= wsum;
  qStarX /= wsum;
  qStarY /= wsum;
  // a = sum w conj(ph) qh / sum w |ph|^2, complex parts.
  double denom = 0.0;
  double aRe = 0.0;
  double aIm = 0.0;
  for (int i = 0; i < n; i++) {
    final double phx = fromX[i] - pStarX;
    final double phy = fromY[i] - pStarY;
    final double qhx = toX[i] - qStarX;
    final double qhy = toY[i] - qStarY;
    denom += wts[i] * (phx * phx + phy * phy);
    // conj(ph) * qh = (phx - i phy)(qhx + i qhy)
    aRe += wts[i] * (phx * qhx + phy * qhy);
    aIm += wts[i] * (phx * qhy - phy * qhx);
  }
  double rotRe = 1.0;
  double rotIm = 0.0;
  if (denom > 1e-12) {
    aRe /= denom;
    aIm /= denom;
    final double aAbs = math.sqrt(aRe * aRe + aIm * aIm);
    if (aAbs > 1e-12) {
      rotRe = aRe / aAbs;
      rotIm = aIm / aAbs;
    }
  }
  final double vx = px - pStarX;
  final double vy = py - pStarY;
  final double fx = qStarX + rotRe * vx - rotIm * vy;
  final double fy = qStarY + rotIm * vx + rotRe * vy;
  return <double>[fx - px, fy - py];
}

/// The grid re-densified to [newRows] x [newCols] without
/// resetting the warp: each new control point's displacement
/// is the old field bilinearly sampled at its identity
/// position (in fraction space, so it is aspect-free), so
/// the picture barely changes when the density chip flips.
WarpSettings warpResampleGrid(
  WarpSettings settings,
  int newRows,
  int newCols,
) {
  final int rows = newRows.clamp(2, 8).toInt();
  final int cols = newCols.clamp(2, 8).toInt();
  if (rows == settings.rows && cols == settings.cols) {
    return settings;
  }
  final List<double> oldPts = settings.effectivePoints;
  final List<double> identity =
      warpIdentityPoints(settings.rows, settings.cols);
  final List<double> dispFrac = <double>[
    for (int i = 0; i < oldPts.length; i++)
      oldPts[i] - identity[i],
  ];
  double sampleDisp(double fx, double fy, int component) {
    final double gx =
        (fx * (settings.cols - 1)).clamp(0.0, settings.cols - 1.0).toDouble();
    final double gy =
        (fy * (settings.rows - 1)).clamp(0.0, settings.rows - 1.0).toDouble();
    final int x0 = gx.floor();
    final int y0 = gy.floor();
    final int x1 = math.min(x0 + 1, settings.cols - 1);
    final int y1 = math.min(y0 + 1, settings.rows - 1);
    final double tx = gx - x0;
    final double ty = gy - y0;
    double at(int r, int c) =>
        dispFrac[(r * settings.cols + c) * 2 + component];
    final double top = at(y0, x0) * (1 - tx) + at(y0, x1) * tx;
    final double bot = at(y1, x0) * (1 - tx) + at(y1, x1) * tx;
    return top * (1 - ty) + bot * ty;
  }

  final List<double> newIdentity = warpIdentityPoints(rows, cols);
  final List<double> newPoints = <double>[
    for (int i = 0; i + 1 < newIdentity.length; i += 2) ...<double>[
      newIdentity[i] +
          sampleDisp(newIdentity[i], newIdentity[i + 1], 0),
      newIdentity[i + 1] +
          sampleDisp(newIdentity[i], newIdentity[i + 1], 1),
    ],
  ];
  return settings.copyWith(rows: rows, cols: cols, points: newPoints);
}
