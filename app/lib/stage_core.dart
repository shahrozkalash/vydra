/// Stage core (Sheroz 2026-12-21: "don't patch, upgrade like
/// the developers do").
///
/// The preview/export stage is a CANVAS with layers, never a
/// video texture stretched to hide its own edges:
///
///   1. CanvasBackground — an explicit layer the user owns
///      (solid colour by default; gradient or blurred-fill
///      ONLY when the user picks them). Moving/scaling a clip
///      reveals THIS layer, cleanly. No edge-pixel streaks, no
///      accidental blur: blur exists only as a chosen style.
///   2. ClipLayer — media fitted into the canvas by an
///      explicit fit mode, then transformed (centre, scale,
///      rotation, opacity) by evaluated keyframes. The layer
///      is clipped to the canvas; pixels outside the media
///      rect are transparent, so the background shows.
///   3. Overlay/text layers above, same transform model.
///
/// Keyframe easing is a cubic-bezier curve (graph editor):
/// named presets are just control points; the graph edits the
/// points directly. Evaluation is identical in preview and
/// export because both call [StageTransform.evaluate] /
/// [BezierEasing.transform].
library;

import 'dart:math' as math;

/// How media fits the canvas before its transform applies.
enum StageFit { cover, contain, fill }

/// The canvas background: a first-class layer, not whatever
/// happens to be behind the video texture.
sealed class CanvasBackground {
  const CanvasBackground();

  /// Default: clean solid black. A moved clip reveals black,
  /// never streaks or blur.
  static const CanvasBackground standard = SolidBackground(0xFF000000);

  Map<String, dynamic> toJson();

  static CanvasBackground fromJson(dynamic raw) {
    if (raw is Map) {
      switch (raw['kind']) {
        case 'gradient':
          return GradientBackground(
            (raw['top'] as num?)?.toInt() ?? 0xFF101010,
            (raw['bottom'] as num?)?.toInt() ?? 0xFF000000,
          );
        case 'blurFill':
          // Explicit user choice only — never a fallback.
          return BlurFillBackground(
            sigma: (raw['sigma'] as num?)?.toDouble() ?? 24,
            dim: (raw['dim'] as num?)?.toDouble() ?? 0.25,
          );
        case 'solid':
          return SolidBackground(
            (raw['argb'] as num?)?.toInt() ?? 0xFF000000,
          );
      }
    }
    return standard;
  }
}

class SolidBackground extends CanvasBackground {
  const SolidBackground(this.argb);
  final int argb;
  @override
  Map<String, dynamic> toJson() =>
      <String, dynamic>{'kind': 'solid', 'argb': argb};
}

class GradientBackground extends CanvasBackground {
  const GradientBackground(this.topArgb, this.bottomArgb);
  final int topArgb;
  final int bottomArgb;
  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': 'gradient',
        'top': topArgb,
        'bottom': bottomArgb,
      };
}

/// Blurred copy of the media as background. Exists ONLY as a
/// deliberate style pick; the stage never invents it.
class BlurFillBackground extends CanvasBackground {
  const BlurFillBackground({this.sigma = 24, this.dim = 0.25});
  final double sigma;
  final double dim;
  @override
  Map<String, dynamic> toJson() =>
      <String, dynamic>{'kind': 'blurFill', 'sigma': sigma, 'dim': dim};
}

/// Cubic-bezier easing: the graph-editor model. Presets are
/// control points; custom curves store their points.
class BezierEasing {
  const BezierEasing(this.x1, this.y1, this.x2, this.y2);

  final double x1;
  final double y1;
  final double x2;
  final double y2;

  static const BezierEasing linear = BezierEasing(0, 0, 1, 1);
  static const BezierEasing easeIn = BezierEasing(0.42, 0, 1, 1);
  static const BezierEasing easeOut = BezierEasing(0, 0, 0.58, 1);
  static const BezierEasing easeInOut = BezierEasing(0.42, 0, 0.58, 1);
  static const BezierEasing cubicIn = BezierEasing(0.55, 0.055, 0.675, 0.19);
  static const BezierEasing cubicOut = BezierEasing(0.215, 0.61, 0.355, 1);

  static const Map<String, BezierEasing> presets = <String, BezierEasing>{
    'linear': linear,
    'easeIn': easeIn,
    'easeOut': easeOut,
    'easeInOut': easeInOut,
    'cubicIn': cubicIn,
    'cubicOut': cubicOut,
  };

  /// Resolve a stored easing name ('easeOut') or custom curve
  /// ('bezier:0.1,0.7,0.3,1') to control points.
  static BezierEasing parse(String name) {
    final BezierEasing? preset = presets[name];
    if (preset != null) return preset;
    if (name.startsWith('bezier:')) {
      final List<double> p = name
          .substring(7)
          .split(',')
          .map((String s) => double.tryParse(s) ?? 0)
          .toList();
      if (p.length == 4) return BezierEasing(p[0], p[1], p[2], p[3]);
    }
    return linear;
  }

  String get storageName {
    for (final MapEntry<String, BezierEasing> e in presets.entries) {
      if (e.value == this) return e.key;
    }
    return 'bezier:$x1,$y1,$x2,$y2';
  }

  double _sampleX(double t) =>
      3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t;

  double _sampleY(double t) =>
      3 * (1 - t) * (1 - t) * t * y1 + 3 * (1 - t) * t * t * y2 + t * t * t;

  double _sampleDerivativeX(double t) =>
      3 * (1 - t) * (1 - t) * x1 +
      6 * (1 - t) * t * (x2 - x1) +
      3 * t * t * (1 - x2);

  /// Eased progress for linear progress [x] (0..1). Newton
  /// solve with bisection fallback — the standard solver.
  double transform(double x) {
    final double c = x.clamp(0.0, 1.0).toDouble();
    if (c == 0 || c == 1) return c;
    double t = c;
    for (int i = 0; i < 8; i++) {
      final double err = _sampleX(t) - c;
      if (err.abs() < 1e-6) return _sampleY(t);
      final double d = _sampleDerivativeX(t);
      if (d.abs() < 1e-6) break;
      t -= err / d;
    }
    double lo = 0;
    double hi = 1;
    t = c;
    while (hi - lo > 1e-6) {
      if (_sampleX(t) < c) {
        lo = t;
      } else {
        hi = t;
      }
      t = (lo + hi) / 2;
    }
    return _sampleY(t);
  }

  /// Graph-editor polyline: [n]+1 points (x, y) across 0..1.
  List<(double, double)> graphPoints([int n = 32]) =>
      <(double, double)>[
        for (int i = 0; i <= n; i++)
          (i / n, transform(i / n)),
      ];

  @override
  bool operator ==(Object other) =>
      other is BezierEasing &&
      other.x1 == x1 &&
      other.y1 == y1 &&
      other.x2 == x2 &&
      other.y2 == y2;

  @override
  int get hashCode => Object.hash(x1, y1, x2, y2);
}

/// One layer's evaluated transform on the canvas. Centre is a
/// canvas fraction; scale multiplies the fitted size.
class StageTransform {
  const StageTransform({
    this.cx = 0.5,
    this.cy = 0.5,
    this.scale = 1.0,
    this.rotationDeg = 0.0,
    this.opacity = 1.0,
  });

  final double cx;
  final double cy;
  final double scale;
  final double rotationDeg;
  final double opacity;

  static const StageTransform identity = StageTransform();

  factory StageTransform.fromFrame(Map<String, double> f) => StageTransform(
        cx: f['x'] ?? 0.5,
        cy: f['y'] ?? 0.5,
        scale: f['scale'] ?? 1.0,
        rotationDeg: f['rot'] ?? 0.0,
        opacity: (f['opacity'] ?? 1.0).clamp(0.0, 1.0).toDouble(),
      );

  bool get isIdentity =>
      cx == 0.5 && cy == 0.5 && scale == 1.0 && rotationDeg == 0.0;

  /// The media rect inside a canvas of [canvasW]x[canvasH] for
  /// media aspect [mediaAspect], after fit + transform, as
  /// (left, top, width, height) in canvas pixels. Rotation is
  /// applied around the rect centre by the renderer; the rect
  /// itself is axis-aligned here. Any canvas area outside this
  /// rect shows the CanvasBackground — by design.
  (double, double, double, double) mediaRect({
    required double canvasW,
    required double canvasH,
    required double mediaAspect,
    StageFit fit = StageFit.cover,
  }) {
    final double canvasAspect = canvasW / canvasH;
    double w;
    double h;
    switch (fit) {
      case StageFit.cover:
        if (mediaAspect > canvasAspect) {
          h = canvasH;
          w = h * mediaAspect;
        } else {
          w = canvasW;
          h = w / mediaAspect;
        }
      case StageFit.contain:
        if (mediaAspect > canvasAspect) {
          w = canvasW;
          h = w / mediaAspect;
        } else {
          h = canvasH;
          w = h * mediaAspect;
        }
      case StageFit.fill:
        w = canvasW;
        h = canvasH;
    }
    w *= scale;
    h *= scale;
    final double left = cx * canvasW - w / 2;
    final double top = cy * canvasH - h / 2;
    return (left, top, w, h);
  }

  /// Fraction of the canvas NOT covered by the (unrotated)
  /// media rect — exactly what the background layer must
  /// paint. 0 when the clip covers the canvas.
  double uncoveredFraction({
    required double canvasW,
    required double canvasH,
    required double mediaAspect,
    StageFit fit = StageFit.cover,
  }) {
    final (double l, double t, double w, double h) = mediaRect(
      canvasW: canvasW,
      canvasH: canvasH,
      mediaAspect: mediaAspect,
      fit: fit,
    );
    final double ix = math.max(0.0, math.min(l + w, canvasW) - math.max(l, 0.0));
    final double iy = math.max(0.0, math.min(t + h, canvasH) - math.max(t, 0.0));
    return 1 - (ix * iy) / (canvasW * canvasH);
  }
}

/// Diamond-button state for a selected item (CapCut flow):
/// the button is always visible while an item is selected;
/// filled = a keyframe sits at the playhead (tap removes),
/// hollow = none there (tap adds holding current values).
enum DiamondState { hidden, add, remove }

DiamondState diamondState({
  required bool itemSelected,
  required bool playheadInsideItem,
  required bool keyframeAtPlayhead,
}) {
  if (!itemSelected || !playheadInsideItem) return DiamondState.hidden;
  return keyframeAtPlayhead ? DiamondState.remove : DiamondState.add;
}

/// Panel layout rule: the preview keeps at least this share
/// of the stage height whatever panel is open; panels take
/// the rest and scroll internally. The preview never hides.
const double kPreviewMinShare = 0.42;

double panelMaxHeight(double stageHeight) =>
    stageHeight * (1 - kPreviewMinShare);
