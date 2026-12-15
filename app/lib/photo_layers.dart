import 'project.dart';

/// Phase 6 (Photo Editor): the photo document model.
///
/// A [PhotoDoc] is a canvas plus an ordered layer stack
/// (bottom first, top = front). Every transform is stored in
/// canvas fractions, so the same document renders the screen
/// preview and the full-resolution export through the native
/// compositor. The document persists inside the project JSON
/// (key 'photoDoc'); old photo projects without one migrate to
/// a one-layer stack on first open.

/// The blend modes the native compositor truly implements
/// (W3C separable formulas + addition).
const List<String> kPhotoBlendModes = <String>[
  'normal',
  'multiply',
  'screen',
  'overlay',
  'soft-light',
  'hard-light',
  'darken',
  'lighten',
  'difference',
  'addition',
];

String photoBlendLabel(String mode) {
  switch (mode) {
    case 'soft-light':
      return 'Soft light';
    case 'hard-light':
      return 'Hard light';
    default:
      return mode.isEmpty
          ? mode
          : mode[0].toUpperCase() + mode.substring(1);
  }
}

/// One brush stroke of a layer mask. Points are canvas
/// fractions, stored flat [x0, y0, x1, y1, ...] rounded to 4
/// decimals to keep the JSON lean. Painted masks are
/// rasterized from these strokes (white = revealed); an
/// [erase] stroke cuts back. A layer with NO strokes has no
/// mask at all (fully revealed); once any stroke exists, the
/// raster starts transparent and paint strokes reveal.
class PhotoMaskStroke {
  const PhotoMaskStroke({
    required this.erase,
    required this.size,
    required this.softness,
    required this.opacity,
    required this.points,
  });

  final bool erase;

  /// Brush diameter as a fraction of the canvas width.
  final double size;

  /// 0 = hard edge, 1 = fully soft.
  final double softness;

  /// Stroke strength 0..1.
  final double opacity;

  /// Flat canvas-fraction points.
  final List<double> points;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'erase': erase,
      'size': size,
      'soft': softness,
      'op': opacity,
      'pts': points,
    };
  }

  factory PhotoMaskStroke.fromJson(Map<String, Object?> json) {
    final raw = json['pts'];
    return PhotoMaskStroke(
      erase: json['erase'] == true,
      size: (json['size'] as num?)?.toDouble() ?? 0.15,
      softness: (json['soft'] as num?)?.toDouble() ?? 0.5,
      opacity: (json['op'] as num?)?.toDouble() ?? 1.0,
      points: raw is List
          ? raw.whereType<num>().map((n) => n.toDouble()).toList()
          : const <double>[],
    );
  }
}

/// Recolour (+86, the lipstick round): the shading-preserving
/// dye from tools/recolor_tools.py v3, carried by an adjustment
/// layer. The native compositor recolours the accumulated stack
/// BELOW the layer toward [colorArgb], keeping each pixel's own
/// luminance deviation/texture and tracking its saturation, then
/// blends by the layer mask (painted with Mask Brush; no mask =
/// whole frame) and [strength]. Null on a layer = off, and old
/// projects therefore render bit-identically.
class RecolourSettings {
  const RecolourSettings({
    this.colorArgb = 0xFFD81F3E,
    this.strength = 1.0,
    this.gamma = 1.0,
    this.feather = 0.15,
    this.preserveHighlights = 0.5,
    this.saturationScale = 1.0,
    this.saturationMatch = 0.5,
  });

  factory RecolourSettings.fromJson(Map<String, Object?> json) {
    double readD(String key, double fallback, double lo, double hi) =>
        (((json[key] as num?)?.toDouble() ?? fallback).clamp(lo, hi))
            .toDouble();
    return RecolourSettings(
      colorArgb: (json['color'] as num?)?.toInt() ?? 0xFFD81F3E,
      strength: readD('strength', 1.0, 0.0, 1.0),
      gamma: readD('gamma', 1.0, 0.2, 3.0),
      feather: readD('feather', 0.15, 0.0, 1.0),
      preserveHighlights: readD('preserveHighlights', 0.5, 0.0, 1.0),
      saturationScale: readD('saturationScale', 1.0, 0.0, 2.0),
      saturationMatch: readD('saturationMatch', 0.5, 0.0, 1.0),
    );
  }

  /// Target colour (ARGB; alpha ignored by the dye).
  final int colorArgb;

  /// 0..1 blend of the dye over the original.
  final double strength;

  /// Shading mid-tone rebalance (recolor_tools.py `gamma`).
  final double gamma;

  /// Mask-edge softening 0..1 (native matte blur, sigma =
  /// feather * 0.01 * short side — the qualifier blur's scale,
  /// so the edge looks the same at preview and export size).
  final double feather;

  /// 0..1 how much near-white, low-saturation pixels (gloss,
  /// teeth, speculars) resist the dye.
  final double preserveHighlights;

  /// 0..2 scales the target colour's saturation.
  final double saturationScale;

  /// 0..1 saturation-tracking strength beyond proportional.
  final double saturationMatch;

  bool get isActive => strength > 0.0;

  RecolourSettings copyWith({
    int? colorArgb,
    double? strength,
    double? gamma,
    double? feather,
    double? preserveHighlights,
    double? saturationScale,
    double? saturationMatch,
  }) {
    return RecolourSettings(
      colorArgb: colorArgb ?? this.colorArgb,
      strength: strength ?? this.strength,
      gamma: gamma ?? this.gamma,
      feather: feather ?? this.feather,
      preserveHighlights:
          preserveHighlights ?? this.preserveHighlights,
      saturationScale: saturationScale ?? this.saturationScale,
      saturationMatch: saturationMatch ?? this.saturationMatch,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'color': colorArgb,
        'strength': strength,
        'gamma': gamma,
        'feather': feather,
        'preserveHighlights': preserveHighlights,
        'saturationScale': saturationScale,
        'saturationMatch': saturationMatch,
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Blend If (+86): Photoshop-style luma-range layer blending.
/// The layer shows only where BOTH gates pass: "This Layer"
/// gates on the layer's own pixel luma (for an adjustment /
/// recolour layer, the luma of its RESULT), "Underlying Layer"
/// on the accumulated stack below it. Each gate has a black
/// point and a white point; Photoshop's alt-drag split is a
/// point + feather pair here (the touch pattern): the weight
/// ramps with a smoothstep across [point - feather/2,
/// point + feather/2], so splitting the white slider to
/// restore lip gloss is "white point ~85%, feather ~30%".
/// Defaults (black 0, white 1, feathers 0) pass every pixel —
/// a bit-exact no-op — and null on a layer is off entirely.
class BlendIfSettings {
  const BlendIfSettings({
    this.thisBlack = 0.0,
    this.thisBlackFeather = 0.0,
    this.thisWhite = 1.0,
    this.thisWhiteFeather = 0.0,
    this.underBlack = 0.0,
    this.underBlackFeather = 0.0,
    this.underWhite = 1.0,
    this.underWhiteFeather = 0.0,
  });

  factory BlendIfSettings.fromJson(Map<String, Object?> json) {
    double readD(String key, double fallback) =>
        (((json[key] as num?)?.toDouble() ?? fallback)
                .clamp(0.0, 1.0))
            .toDouble();
    return BlendIfSettings(
      thisBlack: readD('thisBlack', 0.0),
      thisBlackFeather: readD('thisBlackFeather', 0.0),
      thisWhite: readD('thisWhite', 1.0),
      thisWhiteFeather: readD('thisWhiteFeather', 0.0),
      underBlack: readD('underBlack', 0.0),
      underBlackFeather: readD('underBlackFeather', 0.0),
      underWhite: readD('underWhite', 1.0),
      underWhiteFeather: readD('underWhiteFeather', 0.0),
    );
  }

  final double thisBlack;
  final double thisBlackFeather;
  final double thisWhite;
  final double thisWhiteFeather;
  final double underBlack;
  final double underBlackFeather;
  final double underWhite;
  final double underWhiteFeather;

  bool get isDefault =>
      thisBlack == 0.0 &&
      thisBlackFeather == 0.0 &&
      thisWhite == 1.0 &&
      thisWhiteFeather == 0.0 &&
      underBlack == 0.0 &&
      underBlackFeather == 0.0 &&
      underWhite == 1.0 &&
      underWhiteFeather == 0.0;

  BlendIfSettings copyWith({
    double? thisBlack,
    double? thisBlackFeather,
    double? thisWhite,
    double? thisWhiteFeather,
    double? underBlack,
    double? underBlackFeather,
    double? underWhite,
    double? underWhiteFeather,
  }) {
    return BlendIfSettings(
      thisBlack: thisBlack ?? this.thisBlack,
      thisBlackFeather: thisBlackFeather ?? this.thisBlackFeather,
      thisWhite: thisWhite ?? this.thisWhite,
      thisWhiteFeather: thisWhiteFeather ?? this.thisWhiteFeather,
      underBlack: underBlack ?? this.underBlack,
      underBlackFeather:
          underBlackFeather ?? this.underBlackFeather,
      underWhite: underWhite ?? this.underWhite,
      underWhiteFeather:
          underWhiteFeather ?? this.underWhiteFeather,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'thisBlack': thisBlack,
        'thisBlackFeather': thisBlackFeather,
        'thisWhite': thisWhite,
        'thisWhiteFeather': thisWhiteFeather,
        'underBlack': underBlack,
        'underBlackFeather': underBlackFeather,
        'underWhite': underWhite,
        'underWhiteFeather': underWhiteFeather,
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Perspective Stretch / Vanishing Point (+87): pin a facade
/// plane's four corners and extend it along its own plane in
/// true perspective (make a building taller). Carried by an
/// adjustment layer; the native compositor warps the
/// accumulated stack below through the plane homography
/// (tools/warp_tools.py `perspective_stretch` maths, Dart
/// twin in vanish_math.dart). Non-destructive: corners,
/// extension, mode and feather stay editable, and null on a
/// layer (every old project) renders bit-identically.
class VanishSettings {
  const VanishSettings({
    this.corners = const <double>[
      0.30, 0.35, // TL
      0.70, 0.35, // TR
      0.70, 0.75, // BR
      0.30, 0.75, // BL
    ],
    this.extension = 0.5,
    this.mode = 'repeat',
    this.feather = 0.3,
  });

  factory VanishSettings.fromJson(Map<String, Object?> json) {
    final raw = json['corners'];
    final List<double> corners = raw is List
        ? raw.whereType<num>().map((n) => n.toDouble()).toList()
        : const <double>[];
    double readD(String key, double fallback, double lo, double hi) =>
        (((json[key] as num?)?.toDouble() ?? fallback).clamp(lo, hi))
            .toDouble();
    return VanishSettings(
      corners: corners.length == 8
          ? corners
          : const VanishSettings().corners,
      extension: readD('extension', 0.5, 0.0, 2.0),
      mode: json['mode'] == 'stretch' ? 'stretch' : 'repeat',
      feather: readD('feather', 0.3, 0.0, 1.0),
    );
  }

  /// Flat canvas fractions [tlx, tly, trx, try, brx, bry,
  /// blx, bly]. May sit slightly outside the canvas (a facade
  /// edge at the frame edge).
  final List<double> corners;

  /// Plane heights added above the top edge, 0..2 (1 doubles
  /// the facade height). 0 = no-op.
  final double extension;

  /// 'repeat' (floors tile, mirrored at each join) or
  /// 'stretch' (the whole facade texture stretches).
  final String mode;

  /// Edge feather 0..1 (plane-space ramp, vanish_math.dart).
  final double feather;

  bool get isActive => extension > 0.001;

  VanishSettings copyWith({
    List<double>? corners,
    double? extension,
    String? mode,
    double? feather,
  }) {
    return VanishSettings(
      corners: corners ?? this.corners,
      extension: extension ?? this.extension,
      mode: mode ?? this.mode,
      feather: feather ?? this.feather,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'corners': corners,
        'extension': extension,
        'mode': mode,
        'feather': feather,
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Auto-Blend (+88): Photoshop's Auto-Blend Layers for a
/// pasted image layer (donor face / lips) over the stack
/// below. The native compositor hides the seam with a
/// distance-feathered alpha (the painted mask's signed
/// distance field drives the ramp, so the transition band
/// follows the mask shape) and harmonises tone with a
/// boundary-anchored low-frequency correction field (the
/// base-minus-source difference in a ring around the
/// boundary, spread smoothly over the region — see
/// tools/blend_tools.py / blend_math.dart). Non-destructive:
/// strength / feather / tone stay editable, and null on a
/// layer (every old project) renders bit-identically.
class AutoBlendSettings {
  const AutoBlendSettings({
    this.strength = 1.0,
    this.feather = 0.35,
    this.toneMatch = 1.0,
  });

  factory AutoBlendSettings.fromJson(Map<String, Object?> json) {
    double readD(String key, double fallback) =>
        (((json[key] as num?)?.toDouble() ?? fallback)
                .clamp(0.0, 1.0))
            .toDouble();
    return AutoBlendSettings(
      strength: readD('strength', 1.0),
      feather: readD('feather', 0.35),
      toneMatch: readD('toneMatch', 1.0),
    );
  }

  /// 0..1 master amount: 0 is the plain composite exactly.
  final double strength;

  /// 0..1 seam feather; the native pass maps it to a
  /// distance-band half-width of feather * 0.03 * short side
  /// (0.35 is ~10px on a 960px-wide canvas, the face-swap
  /// proof's setting), so the seam looks the same at preview
  /// and export size.
  final double feather;

  /// 0..1 how strongly the boundary tone correction is
  /// applied (0 = feather only, colours untouched).
  final double toneMatch;

  bool get isActive => strength > 0.0;

  AutoBlendSettings copyWith({
    double? strength,
    double? feather,
    double? toneMatch,
  }) {
    return AutoBlendSettings(
      strength: strength ?? this.strength,
      feather: feather ?? this.feather,
      toneMatch: toneMatch ?? this.toneMatch,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'strength': strength,
        'feather': feather,
        'toneMatch': toneMatch,
      };

  Map<String, Object?> toNativeMap() => toJson();
}


/// One Liquify brush stroke (+89): the brush that made it
/// plus its path. [samples] is flat [x, y, dx, dy, ...] in
/// canvas fractions (x/dx of canvas width, y/dy of canvas
/// height): (x, y) is the brush centre at that sample and
/// (dx, dy) the movement that brought it there, so the
/// stroke's total push is the sum of its deltas whatever the
/// sample density. [radiusFrac] is the brush radius as a
/// fraction of canvas width (a circle in pixels at any
/// aspect); [strength] 0..1 scales every push. The stroke
/// list is the whole state — the field rebuilds from it, so
/// undo-last-stroke and reset are exact (liquify_math.dart).
class LiquifyStroke {
  const LiquifyStroke({
    required this.radiusFrac,
    required this.strength,
    required this.samples,
  });

  factory LiquifyStroke.fromJson(Map<String, Object?> json) {
    final raw = json['samples'];
    return LiquifyStroke(
      radiusFrac: (((json['radius'] as num?)?.toDouble() ?? 0.15)
              .clamp(0.005, 1.0))
          .toDouble(),
      strength: (((json['strength'] as num?)?.toDouble() ?? 1.0)
              .clamp(0.0, 1.0))
          .toDouble(),
      samples: raw is List
          ? raw.whereType<num>().map((n) => n.toDouble()).toList()
          : const <double>[],
    );
  }

  final double radiusFrac;
  final double strength;
  final List<double> samples;

  /// True when the stroke actually pushes anything.
  bool get isActive {
    if (strength <= 0) return false;
    for (int i = 2; i + 1 < samples.length; i += 4) {
      if (samples[i] != 0 || samples[i + 1] != 0) return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'radius': radiusFrac,
        'strength': strength,
        'samples': samples,
      };
}

/// Liquify / Reshape (+89): Photoshop's Forward Warp brush
/// carried by an adjustment layer (the Perspective pattern):
/// the native compositor warps everything below through the
/// strokes' displacement field, then this layer's painted
/// mask / Blend If gate the warped result against the
/// unwarped stack — paint the mask over the jawline and only
/// the reshaped jawline shows (the double-chin workflow,
/// with or without a duplicate layer below). Null, or no
/// active stroke, renders bit-identically.
class LiquifySettings {
  const LiquifySettings({this.strokes = const <LiquifyStroke>[]});

  factory LiquifySettings.fromJson(Map<String, Object?> json) {
    final raw = json['strokes'];
    return LiquifySettings(
      strokes: raw is List
          ? raw
              .whereType<Map>()
              .map((m) => LiquifyStroke.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <LiquifyStroke>[],
    );
  }

  final List<LiquifyStroke> strokes;

  bool get isActive => strokes.any((s) => s.isActive);

  LiquifySettings copyWith({List<LiquifyStroke>? strokes}) =>
      LiquifySettings(strokes: strokes ?? this.strokes);

  Map<String, Object?> toJson() => <String, Object?>{
        'strokes': strokes.map((s) => s.toJson()).toList(),
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Warp (+96): Photoshop grid Warp + Puppet Warp in one
/// settings object, carried by an adjustment layer like
/// Liquify. [mode] 'grid' drags the points of a regular
/// [rows] x [cols] control grid (split lines); [points] is
/// the flat destination list [x, y, ...] in canvas fractions
/// (empty = the identity grid, untouched). [mode] 'puppet'
/// drops pins on the layer's painted mask (the deform
/// region — outside it the render is byte-identical) and
/// drags them with MLS-rigid deformation; [pins] is flat
/// [x, y, targetX, targetY, ...] in canvas fractions, a pin
/// whose target equals its start is held fixed. [feather]
/// is the puppet interior ramp as a fraction of the canvas
/// short side. Maths: tools/warp_tools.py grid_warp /
/// puppet_warp, Dart twin in warp_math.dart. Null (every
/// old project) = off, bit-exact.
class WarpSettings {
  const WarpSettings({
    this.mode = 'grid',
    this.rows = 4,
    this.cols = 4,
    this.points = const <double>[],
    this.pins = const <double>[],
    this.feather = 0.012,
  });

  factory WarpSettings.fromJson(Map<String, Object?> json) {
    int dim(String key) =>
        (((json[key] as num?)?.toInt() ?? 4).clamp(2, 8)).toInt();
    final int rows = dim('rows');
    final int cols = dim('cols');
    List<double> nums(String key) {
      final Object? raw = json[key];
      if (raw is! List) return const <double>[];
      return raw
          .whereType<num>()
          .map((num n) => n.toDouble())
          .where((double v) => v.isFinite)
          .map((double v) => v.clamp(-0.25, 1.25).toDouble())
          .toList();
    }

    final List<double> points = nums('points');
    List<double> pins = nums('pins');
    pins = pins.sublist(0, pins.length - pins.length % 4);
    if (pins.length > 24 * 4) pins = pins.sublist(0, 24 * 4);
    return WarpSettings(
      mode: json['mode'] == 'puppet' ? 'puppet' : 'grid',
      rows: rows,
      cols: cols,
      // A points list that does not match the grid shape is
      // corrupt; fall back to the identity grid rather than
      // guessing a reshape.
      points: points.length == rows * cols * 2
          ? points
          : const <double>[],
      pins: pins,
      feather: (((json['feather'] as num?)?.toDouble() ?? 0.012)
              .clamp(0.0, 0.1))
          .toDouble(),
    );
  }

  /// 'grid' | 'puppet'.
  final String mode;

  /// Grid control rows / columns, 2..8 each.
  final int rows;
  final int cols;

  /// Grid destinations, flat canvas fractions, row-major;
  /// empty = identity.
  final List<double> points;

  /// Puppet pins, flat [x, y, targetX, targetY, ...] canvas
  /// fractions, at most 24 pins.
  final List<double> pins;

  /// Puppet mask-interior feather, fraction of short side.
  final double feather;

  bool get isPuppet => mode == 'puppet';

  /// The destination grid, materialised: [points] when it
  /// matches the shape, else the identity grid.
  List<double> get effectivePoints {
    if (points.length == rows * cols * 2) return points;
    return <double>[
      for (int r = 0; r < rows; r++)
        for (int c = 0; c < cols; c++) ...<double>[
          cols <= 1 ? 0.0 : c / (cols - 1),
          rows <= 1 ? 0.0 : r / (rows - 1),
        ],
    ];
  }

  bool get isActive {
    if (isPuppet) {
      for (int i = 0; i + 3 < pins.length; i += 4) {
        if ((pins[i + 2] - pins[i]).abs() > 0.0005 ||
            (pins[i + 3] - pins[i + 1]).abs() > 0.0005) {
          return true;
        }
      }
      return false;
    }
    if (points.length != rows * cols * 2) return false;
    for (int r = 0; r < rows; r++) {
      for (int c = 0; c < cols; c++) {
        final int i = (r * cols + c) * 2;
        final double ix = cols <= 1 ? 0.0 : c / (cols - 1);
        final double iy = rows <= 1 ? 0.0 : r / (rows - 1);
        if ((points[i] - ix).abs() > 0.0005 ||
            (points[i + 1] - iy).abs() > 0.0005) {
          return true;
        }
      }
    }
    return false;
  }

  WarpSettings copyWith({
    String? mode,
    int? rows,
    int? cols,
    List<double>? points,
    List<double>? pins,
    double? feather,
  }) {
    return WarpSettings(
      mode: mode ?? this.mode,
      rows: (rows ?? this.rows).clamp(2, 8).toInt(),
      cols: (cols ?? this.cols).clamp(2, 8).toInt(),
      points: points ?? this.points,
      pins: pins ?? this.pins,
      feather: feather ?? this.feather,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'mode': mode,
        'rows': rows,
        'cols': cols,
        if (points.isNotEmpty) 'points': points,
        if (pins.isNotEmpty) 'pins': pins,
        'feather': feather,
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Background Eraser (+95): solid-colour background removal
/// with partial-alpha recovery and colour decontamination
/// (tools/bg_eraser_tools.py), carried by an adjustment
/// layer like Liquify: the native compositor estimates the
/// background colour (corner patches, or the tapped sample
/// point), recovers per-pixel alpha along the colour ray
/// from that background, un-blends the foreground colour,
/// and writes the result with the recovered alpha — glass
/// and translucent plastic survive the cutout. [contiguous]
/// erases only the border-connected background (an enclosed
/// background-coloured hole stays). Null = off, bit-exact.
class BgEraseSettings {
  const BgEraseSettings({
    this.tolerance = 0.5,
    this.contiguous = false,
    this.sampleX,
    this.sampleY,
    this.feather = 0.0,
  });

  factory BgEraseSettings.fromJson(Map<String, Object?> json) {
    double? frac(String key) {
      final num? v = json[key] as num?;
      return v == null ? null : v.toDouble().clamp(0.0, 1.0).toDouble();
    }

    return BgEraseSettings(
      tolerance: (((json['tolerance'] as num?)?.toDouble() ?? 0.5)
              .clamp(0.05, 1.0))
          .toDouble(),
      contiguous: json['contiguous'] == true,
      sampleX: frac('sampleX'),
      sampleY: frac('sampleY'),
      feather: (((json['feather'] as num?)?.toDouble() ?? 0.0)
              .clamp(0.0, 1.0))
          .toDouble(),
    );
  }

  /// 0.05..1 — widens the near-background fade band.
  final double tolerance;

  /// Border-connected background only.
  final bool contiguous;

  /// Sample point in canvas fractions; null = corners.
  final double? sampleX;
  final double? sampleY;

  /// Edge softening 0..1 (sigma = feather * 1% short side).
  final double feather;

  bool get isActive => true;

  BgEraseSettings copyWith({
    double? tolerance,
    bool? contiguous,
    double? sampleX,
    double? sampleY,
    bool clearSample = false,
    double? feather,
  }) =>
      BgEraseSettings(
        tolerance: tolerance ?? this.tolerance,
        contiguous: contiguous ?? this.contiguous,
        sampleX: clearSample ? null : (sampleX ?? this.sampleX),
        sampleY: clearSample ? null : (sampleY ?? this.sampleY),
        feather: feather ?? this.feather,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'tolerance': tolerance,
        if (contiguous) 'contiguous': true,
        if (sampleX != null) 'sampleX': sampleX,
        if (sampleY != null) 'sampleY': sampleY,
        if (feather > 0) 'feather': feather,
      };

  Map<String, Object?> toNativeMap() => toJson();
}

/// Enhancer (+96): the trained MobileEnhanceNet restorer
/// (ai_models/custom_quality_enhancer.onnx) carried by an
/// adjustment layer like Liquify. It restores the synthetic
/// degradation family it was trained on — downscale blur,
/// JPEG artefacts, mild noise — at 512x512 same-size; the
/// native pass tiles it over the stack below at native
/// resolution, blends by [strength], and applies a
/// sharpness gate (effective strength halves until the
/// blend is no softer than the original), so an already
/// decent photo is never smoothed. Default strength is a
/// gentle 0.25: full strength over-smooths good photos
/// (measured sunset sharpness 6.45 -> 4.93). Null = off,
/// bit-exact; old projects carry no 'enhancer' key.
class EnhancerSettings {
  const EnhancerSettings({
    this.strength = 0.25,
    this.enabled = true,
  });

  factory EnhancerSettings.fromJson(Map<String, Object?> json) {
    return EnhancerSettings(
      strength: (((json['strength'] as num?)?.toDouble() ?? 0.25)
              .clamp(0.0, 1.0))
          .toDouble(),
      enabled: json['enabled'] != false,
    );
  }

  /// 0..1 blend toward the restored picture (before the
  /// native sharpness gate, which may lower it further).
  final double strength;

  /// Panel toggle; false keeps the layer but skips the pass.
  final bool enabled;

  bool get isActive => enabled && strength > 0;

  EnhancerSettings copyWith({double? strength, bool? enabled}) =>
      EnhancerSettings(
        strength: strength ?? this.strength,
        enabled: enabled ?? this.enabled,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'strength': strength,
        if (!enabled) 'enabled': false,
      };

  /// Native spec map; [modelPath] is the decoded cache path
  /// of the bundled model (see _enhancerModelPath in
  /// main.dart) — the native pass no-ops without it.
  Map<String, Object?> toNativeMap(String modelPath) =>
      <String, Object?>{
        'strength': strength,
        'modelPath': modelPath,
      };
}

/// Skin Retouch (+98): professional frequency-separation
/// retouch (tools/skin_retouch_tools.py maths) carried by an
/// adjustment layer like Enhancer. Two-scale Lab separation:
/// the pore detail layer stays original, only the tone layer
/// is corrected (dodge & burn evening, colour-blotch pull,
/// blemish outlier clamp, shine compression), mean skin
/// colour preserved, mask = face ellipse x skin weight x
/// Finder subject alpha x gradient edge-protect, so eyes,
/// lips, pakol and background change ~0 (measured: tone
/// deviation -6/-17/-19%, pore detail 0.99-1.01, hue shift
/// <0.5 deg on Sheroz's gate portraits). Manual creative
/// tool only — never in the Passport pipeline. Null = off,
/// bit-exact; old projects carry no 'skinRetouch' key.
class SkinRetouchSettings {
  const SkinRetouchSettings({
    this.strength = 0.6,
    this.detailKeep = 1.0,
    this.enabled = true,
  });

  factory SkinRetouchSettings.fromJson(Map<String, Object?> json) {
    return SkinRetouchSettings(
      strength: (((json['strength'] as num?)?.toDouble() ?? 0.6)
              .clamp(0.0, 1.0))
          .toDouble(),
      detailKeep: (((json['detailKeep'] as num?)?.toDouble() ?? 1.0)
              .clamp(0.0, 1.2))
          .toDouble(),
      enabled: json['enabled'] != false,
    );
  }

  /// 0..1 master correction strength (0.6 = conservative pro
  /// default from the toolbox measurements).
  final double strength;

  /// Pore detail layer gain (1.0 = pores untouched).
  final double detailKeep;

  /// Panel toggle; false keeps the layer but skips the pass.
  final bool enabled;

  bool get isActive => enabled && strength > 0;

  SkinRetouchSettings copyWith({
    double? strength,
    double? detailKeep,
    bool? enabled,
  }) =>
      SkinRetouchSettings(
        strength: strength ?? this.strength,
        detailKeep: detailKeep ?? this.detailKeep,
        enabled: enabled ?? this.enabled,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'strength': strength,
        if (detailKeep != 1.0) 'detailKeep': detailKeep,
        if (!enabled) 'enabled': false,
      };

  /// Native spec map. The native pass locates the face
  /// classically (skin-cluster blob — measured on the gate
  /// portraits; the Finder subject alpha was too weak there)
  /// and no-ops with no face.
  Map<String, Object?> toNativeMap() => <String, Object?>{
        'strength': strength,
        'detailKeep': detailKeep,
      };
}

/// One layer of the photo stack.
class PhotoLayer {
  const PhotoLayer({
    required this.id,
    required this.name,
    required this.type,
    this.visible = true,
    this.locked = false,
    this.opacity = 1.0,
    this.blendMode = 'normal',
    this.cx = 0.5,
    this.cy = 0.5,
    this.rotationDeg = 0.0,
    this.flipH = false,
    this.flipV = false,
    this.sizeA = 1.0,
    this.sizeB = 0.0,
    this.sourcePath,
    this.text,
    this.colorArgb,
    this.bold = false,
    this.shapeKind,
    this.fillGradStartArgb,
    this.fillGradEndArgb,
    this.fillGradAngleDeg = 0.0,
    this.strokeArgb,
    this.strokeWidthFrac = 0.0,
    this.strokeGradStartArgb,
    this.strokeGradEndArgb,
    this.strokeGradAngleDeg = 0.0,
    this.dashLenFrac = 0.0,
    this.dashGapFrac = 0.0,
    this.cornerRadiusFrac = 0.0,
    this.shapeSides = 6,
    this.pathPoints = const <double>[],
    this.pathHandles = const <double>[],
    this.pathClosed = false,
    this.grade,
    this.recolour,
    this.vanish,
    this.blendIf,
    this.autoBlend,
    this.liquify,
    this.warp,
    this.bgErase,
    this.enhancer,
    this.skinRetouch,
    this.maskStrokes = const <PhotoMaskStroke>[],
    this.maskInverted = false,
    this.maskShiftFrac = 0.0,
    this.maskFeatherFrac = 0.0,
    this.clipBelow = false,
  });

  final String id;
  final String name;

  /// image | text | shape | path | adjustment | solid
  final String type;
  final bool visible;
  final bool locked;

  /// 0..1.
  final double opacity;
  final String blendMode;

  /// Centre of the layer, in canvas fractions.
  final double cx;
  final double cy;
  final double rotationDeg;
  final bool flipH;
  final bool flipV;

  /// Per-type size: image = width as a fraction of the canvas
  /// width (aspect preserved); text = font size as a fraction
  /// of the canvas height; shape = width fraction (sizeB =
  /// height fraction); unused for adjustment/solid.
  final double sizeA;
  final double sizeB;

  /// Image layers: the photo file (project media dir).
  final String? sourcePath;

  /// Text layers: the content; colour in [colorArgb].
  final String? text;

  /// Text/shape/solid layers: the ARGB colour.
  final int? colorArgb;

  /// Text layers: bold weight.
  final bool bold;

  /// Shape layers: 'rect' | 'rrect' | 'ellipse' | 'line' |
  /// 'triangle' | 'star' | 'polygon'. ('path' is a layer
  /// [type], not a shapeKind.)
  final String? shapeKind;

  /// Shape/path layers: fill gradient. When BOTH colours
  /// are set, the linear gradient replaces the flat
  /// [colorArgb] fill; when either is null the flat fill
  /// applies. Angle in degrees (direction of the gradient).
  final int? fillGradStartArgb;
  final int? fillGradEndArgb;
  final double fillGradAngleDeg;

  /// Shape/path layers: stroke colour; null = no stroke.
  /// [strokeWidthFrac] is the stroke width as a fraction of
  /// the canvas width.
  final int? strokeArgb;
  final double strokeWidthFrac;

  /// Shape/path layers: stroke gradient, same rule as the
  /// fill gradient — both colours set replaces the flat
  /// [strokeArgb]; either null keeps the flat stroke.
  final int? strokeGradStartArgb;
  final int? strokeGradEndArgb;
  final double strokeGradAngleDeg;

  /// Shape/path layers: dash pattern, both as fractions of
  /// the canvas width. 0 + 0 = solid stroke; dash length 0
  /// with a gap > 0 = dotted stroke. Round caps are implied
  /// by the rasterizer, not stored here.
  final double dashLenFrac;
  final double dashGapFrac;

  /// Shape layers: corner radius for 'rrect', as a fraction
  /// of the canvas width.
  final double cornerRadiusFrac;

  /// Shape layers: polygon side count (default 6); a star
  /// uses it as its point count, and star layers are created
  /// with 5. Any stored value is honoured for either kind.
  final int shapeSides;

  /// Path layers: anchor points, flat canvas-fraction
  /// [x0, y0, x1, y1, ...], in draw order.
  final List<double> pathPoints;

  /// Path layers: per-point curve handles, flat
  /// [inX0, inY0, outX0, outY0, ...] as offsets from the
  /// anchor point in canvas fractions, aligned with
  /// [pathPoints] (four values per point). Empty = straight
  /// segments; the rasterizer treats a missing or
  /// zero-length handle pair as straight.
  final List<double> pathHandles;

  /// Path layers: true = closed path (last point joins the
  /// first); false = open path.
  final bool pathClosed;

  /// Adjustment layers: the grade applied to everything below.
  final GradeSettings? grade;

  /// Adjustment layers: the Recolour dye (+86) applied to
  /// everything below, inside this layer's mask. Null = off.
  final RecolourSettings? recolour;

  /// Adjustment layers: Perspective Stretch (+87) warping
  /// everything below along a pinned facade plane. Null =
  /// off.
  final VanishSettings? vanish;

  /// Any layer: Blend If luma-range gating (+86). Null (or
  /// default values) = shows everywhere, bit-exact.
  final BlendIfSettings? blendIf;

  /// Image layers: Auto-Blend (+88) seam + tone harmonisation
  /// against the stack below. Null = off, bit-exact.
  final AutoBlendSettings? autoBlend;

  /// Adjustment layers: Liquify / Reshape (+89) forward-warp
  /// brush strokes warping everything below, gated by this
  /// layer's mask. Null = off, bit-exact.
  final LiquifySettings? liquify;

  /// Adjustment layers: Warp (+96) grid / puppet warp over
  /// everything below. Null = off, bit-exact.
  final WarpSettings? warp;

  /// Adjustment layers: Background Eraser (+95) solid-colour
  /// background removal over everything below. Null = off,
  /// bit-exact.
  final BgEraseSettings? bgErase;

  /// Adjustment layers: Enhancer (+96) trained restoration
  /// over everything below. Null = off, bit-exact.
  final EnhancerSettings? enhancer;

  /// Adjustment layers: Skin Retouch (+98) professional
  /// frequency-separation retouch over everything below.
  /// Null = off, bit-exact.
  final SkinRetouchSettings? skinRetouch;

  /// Selection modify (+88): contract/expand the painted
  /// mask boundary by this fraction of the canvas short side
  /// (negative contracts — the lips reel's contract-by-6px is
  /// about -0.006 on a 960px canvas — positive expands), and
  /// soften the moved boundary by [maskFeatherFrac]. Applied
  /// when the mask is rasterized (blend_math.dart), so the
  /// Show-mask overlay, preview and export all see the same
  /// modified selection. 0/0 = the painted mask exactly.
  final double maskShiftFrac;
  final double maskFeatherFrac;

  final List<PhotoMaskStroke> maskStrokes;
  final bool maskInverted;

  /// Clipping mask (text/shape/path layers only): when
  /// true, this layer is not drawn itself — its rendered
  /// alpha (glyphs / filled area, transform baked in)
  /// becomes a mask on the layer DIRECTLY BELOW it in the
  /// stack, so that layer shows only inside this layer's
  /// filled area. The binding is positional, not a stored
  /// reference to the layer below: reordering the stack
  /// re-targets the clip to the new neighbour, and
  /// deleting this layer removes the clip with it, so no
  /// clip reference can ever dangle. The source's opacity
  /// scales the mask. Meaningless (and ignored at render)
  /// on other layer types and on the bottom layer.
  final bool clipBelow;

  bool get hasMask => maskStrokes.isNotEmpty;

  PhotoLayer copyWith({
    String? name,
    bool? visible,
    bool? locked,
    double? opacity,
    String? blendMode,
    double? cx,
    double? cy,
    double? rotationDeg,
    bool? flipH,
    bool? flipV,
    double? sizeA,
    double? sizeB,
    String? sourcePath,
    String? text,
    int? colorArgb,
    bool? bold,
    int? fillGradStartArgb,
    int? fillGradEndArgb,
    double? fillGradAngleDeg,
    int? strokeArgb,
    double? strokeWidthFrac,
    int? strokeGradStartArgb,
    int? strokeGradEndArgb,
    double? strokeGradAngleDeg,
    double? dashLenFrac,
    double? dashGapFrac,
    double? cornerRadiusFrac,
    int? shapeSides,
    List<double>? pathPoints,
    List<double>? pathHandles,
    bool? pathClosed,
    GradeSettings? grade,
    bool clearGrade = false,
    RecolourSettings? recolour,
    bool clearRecolour = false,
    VanishSettings? vanish,
    bool clearVanish = false,
    BlendIfSettings? blendIf,
    bool clearBlendIf = false,
    AutoBlendSettings? autoBlend,
    bool clearAutoBlend = false,
    LiquifySettings? liquify,
    bool clearLiquify = false,
    WarpSettings? warp,
    bool clearWarp = false,
    BgEraseSettings? bgErase,
    bool clearBgErase = false,
    EnhancerSettings? enhancer,
    bool clearEnhancer = false,
    SkinRetouchSettings? skinRetouch,
    bool clearSkinRetouch = false,
    List<PhotoMaskStroke>? maskStrokes,
    bool? maskInverted,
    double? maskShiftFrac,
    double? maskFeatherFrac,
    bool? clipBelow,
  }) {
    return PhotoLayer(
      id: id,
      name: name ?? this.name,
      type: type,
      visible: visible ?? this.visible,
      locked: locked ?? this.locked,
      opacity: opacity ?? this.opacity,
      blendMode: blendMode ?? this.blendMode,
      cx: cx ?? this.cx,
      cy: cy ?? this.cy,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      flipH: flipH ?? this.flipH,
      flipV: flipV ?? this.flipV,
      sizeA: sizeA ?? this.sizeA,
      sizeB: sizeB ?? this.sizeB,
      sourcePath: sourcePath ?? this.sourcePath,
      text: text ?? this.text,
      colorArgb: colorArgb ?? this.colorArgb,
      bold: bold ?? this.bold,
      shapeKind: shapeKind,
      fillGradStartArgb: fillGradStartArgb ?? this.fillGradStartArgb,
      fillGradEndArgb: fillGradEndArgb ?? this.fillGradEndArgb,
      fillGradAngleDeg: fillGradAngleDeg ?? this.fillGradAngleDeg,
      strokeArgb: strokeArgb ?? this.strokeArgb,
      strokeWidthFrac: strokeWidthFrac ?? this.strokeWidthFrac,
      strokeGradStartArgb: strokeGradStartArgb ?? this.strokeGradStartArgb,
      strokeGradEndArgb: strokeGradEndArgb ?? this.strokeGradEndArgb,
      strokeGradAngleDeg: strokeGradAngleDeg ?? this.strokeGradAngleDeg,
      dashLenFrac: dashLenFrac ?? this.dashLenFrac,
      dashGapFrac: dashGapFrac ?? this.dashGapFrac,
      cornerRadiusFrac: cornerRadiusFrac ?? this.cornerRadiusFrac,
      shapeSides: shapeSides ?? this.shapeSides,
      pathPoints: pathPoints ?? this.pathPoints,
      pathHandles: pathHandles ?? this.pathHandles,
      pathClosed: pathClosed ?? this.pathClosed,
      grade: clearGrade ? null : (grade ?? this.grade),
      recolour:
          clearRecolour ? null : (recolour ?? this.recolour),
      vanish: clearVanish ? null : (vanish ?? this.vanish),
      blendIf: clearBlendIf ? null : (blendIf ?? this.blendIf),
      autoBlend:
          clearAutoBlend ? null : (autoBlend ?? this.autoBlend),
      liquify: clearLiquify ? null : (liquify ?? this.liquify),
      warp: clearWarp ? null : (warp ?? this.warp),
      bgErase: clearBgErase ? null : (bgErase ?? this.bgErase),
      enhancer: clearEnhancer ? null : (enhancer ?? this.enhancer),
      skinRetouch: clearSkinRetouch
          ? null
          : (skinRetouch ?? this.skinRetouch),
      maskStrokes: maskStrokes ?? this.maskStrokes,
      maskInverted: maskInverted ?? this.maskInverted,
      maskShiftFrac: maskShiftFrac ?? this.maskShiftFrac,
      maskFeatherFrac: maskFeatherFrac ?? this.maskFeatherFrac,
      clipBelow: clipBelow ?? this.clipBelow,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'type': type,
      if (!visible) 'hidden': true,
      if (locked) 'locked': true,
      if (opacity != 1.0) 'op': opacity,
      if (blendMode != 'normal') 'blend': blendMode,
      if (cx != 0.5) 'cx': cx,
      if (cy != 0.5) 'cy': cy,
      if (rotationDeg != 0.0) 'rot': rotationDeg,
      if (flipH) 'fh': true,
      if (flipV) 'fv': true,
      'sa': sizeA,
      if (sizeB != 0.0) 'sb': sizeB,
      if (sourcePath != null) 'src': sourcePath,
      if (text != null) 'text': text,
      if (colorArgb != null) 'color': colorArgb,
      if (bold) 'bold': true,
      if (shapeKind != null) 'shape': shapeKind,
      if (fillGradStartArgb != null) 'fgStart': fillGradStartArgb,
      if (fillGradEndArgb != null) 'fgEnd': fillGradEndArgb,
      if (fillGradAngleDeg != 0.0) 'fgAng': fillGradAngleDeg,
      if (strokeArgb != null) 'stroke': strokeArgb,
      if (strokeWidthFrac != 0.0) 'strokeW': strokeWidthFrac,
      if (strokeGradStartArgb != null) 'sgStart': strokeGradStartArgb,
      if (strokeGradEndArgb != null) 'sgEnd': strokeGradEndArgb,
      if (strokeGradAngleDeg != 0.0) 'sgAng': strokeGradAngleDeg,
      if (dashLenFrac != 0.0) 'dashLen': dashLenFrac,
      if (dashGapFrac != 0.0) 'dashGap': dashGapFrac,
      if (cornerRadiusFrac != 0.0) 'cornerR': cornerRadiusFrac,
      if (shapeSides != 6) 'sides': shapeSides,
      if (pathPoints.isNotEmpty) 'path': pathPoints,
      if (pathHandles.isNotEmpty) 'pathH': pathHandles,
      if (pathClosed) 'pathClosed': true,
      if (grade != null) 'grade': grade!.toJson(),
      if (recolour != null) 'recolour': recolour!.toJson(),
      if (vanish != null) 'vanish': vanish!.toJson(),
      if (blendIf != null && !blendIf!.isDefault)
        'blendIf': blendIf!.toJson(),
      if (autoBlend != null) 'autoBlend': autoBlend!.toJson(),
      if (liquify != null && liquify!.strokes.isNotEmpty)
        'liquify': liquify!.toJson(),
      if (warp != null) 'warp': warp!.toJson(),
      if (bgErase != null) 'bgErase': bgErase!.toJson(),
      if (enhancer != null) 'enhancer': enhancer!.toJson(),
      if (skinRetouch != null) 'skinRetouch': skinRetouch!.toJson(),
      if (maskShiftFrac != 0.0) 'maskShift': maskShiftFrac,
      if (maskFeatherFrac != 0.0) 'maskFeather': maskFeatherFrac,
      if (maskStrokes.isNotEmpty)
        'mask': maskStrokes.map((s) => s.toJson()).toList(),
      if (maskInverted) 'maskInv': true,
      if (clipBelow) 'clipBelow': true,
    };
  }

  factory PhotoLayer.fromJson(Map<String, Object?> json) {
    final rawMask = json['mask'];
    final rawGrade = json['grade'];
    final rawRecolour = json['recolour'];
    final rawVanish = json['vanish'];
    final rawBlendIf = json['blendIf'];
    final rawAutoBlend = json['autoBlend'];
    final rawLiquify = json['liquify'];
    final rawWarp = json['warp'];
    final rawBgErase = json['bgErase'];
    final rawEnhancer = json['enhancer'];
    final rawSkinRetouch = json['skinRetouch'];
    final rawPath = json['path'];
    final rawHandles = json['pathH'];
    return PhotoLayer(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Layer',
      type: json['type'] as String? ?? 'image',
      visible: json['hidden'] != true,
      locked: json['locked'] == true,
      opacity: (json['op'] as num?)?.toDouble() ?? 1.0,
      blendMode: json['blend'] as String? ?? 'normal',
      cx: (json['cx'] as num?)?.toDouble() ?? 0.5,
      cy: (json['cy'] as num?)?.toDouble() ?? 0.5,
      rotationDeg: (json['rot'] as num?)?.toDouble() ?? 0.0,
      flipH: json['fh'] == true,
      flipV: json['fv'] == true,
      sizeA: (json['sa'] as num?)?.toDouble() ?? 1.0,
      sizeB: (json['sb'] as num?)?.toDouble() ?? 0.0,
      sourcePath: json['src'] as String?,
      text: json['text'] as String?,
      colorArgb: (json['color'] as num?)?.toInt(),
      bold: json['bold'] == true,
      shapeKind: json['shape'] as String?,
      fillGradStartArgb: (json['fgStart'] as num?)?.toInt(),
      fillGradEndArgb: (json['fgEnd'] as num?)?.toInt(),
      fillGradAngleDeg: (json['fgAng'] as num?)?.toDouble() ?? 0.0,
      strokeArgb: (json['stroke'] as num?)?.toInt(),
      strokeWidthFrac: (json['strokeW'] as num?)?.toDouble() ?? 0.0,
      strokeGradStartArgb: (json['sgStart'] as num?)?.toInt(),
      strokeGradEndArgb: (json['sgEnd'] as num?)?.toInt(),
      strokeGradAngleDeg: (json['sgAng'] as num?)?.toDouble() ?? 0.0,
      dashLenFrac: (json['dashLen'] as num?)?.toDouble() ?? 0.0,
      dashGapFrac: (json['dashGap'] as num?)?.toDouble() ?? 0.0,
      cornerRadiusFrac: (json['cornerR'] as num?)?.toDouble() ?? 0.0,
      shapeSides: (json['sides'] as num?)?.toInt() ?? 6,
      pathPoints: rawPath is List
          ? rawPath.whereType<num>().map((n) => n.toDouble()).toList()
          : const <double>[],
      pathHandles: rawHandles is List
          ? rawHandles.whereType<num>().map((n) => n.toDouble()).toList()
          : const <double>[],
      pathClosed: json['pathClosed'] == true,
      grade: rawGrade is Map
          ? GradeSettings.fromJson(
              Map<String, dynamic>.from(
                  rawGrade.map((k, v) => MapEntry(k.toString(), v))))
          : null,
      recolour: rawRecolour is Map
          ? RecolourSettings.fromJson(
              rawRecolour.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      vanish: rawVanish is Map
          ? VanishSettings.fromJson(
              rawVanish.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      blendIf: rawBlendIf is Map
          ? BlendIfSettings.fromJson(
              rawBlendIf.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      autoBlend: rawAutoBlend is Map
          ? AutoBlendSettings.fromJson(
              rawAutoBlend.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      liquify: rawLiquify is Map
          ? LiquifySettings.fromJson(
              rawLiquify.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      warp: rawWarp is Map
          ? WarpSettings.fromJson(
              rawWarp.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      bgErase: rawBgErase is Map
          ? BgEraseSettings.fromJson(
              rawBgErase.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      enhancer: rawEnhancer is Map
          ? EnhancerSettings.fromJson(
              rawEnhancer.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      skinRetouch: rawSkinRetouch is Map
          ? SkinRetouchSettings.fromJson(
              rawSkinRetouch.map((k, v) => MapEntry(k.toString(), v)))
          : null,
      maskShiftFrac: ((json['maskShift'] as num?)?.toDouble() ?? 0.0)
          .clamp(-0.05, 0.05)
          .toDouble(),
      maskFeatherFrac:
          ((json['maskFeather'] as num?)?.toDouble() ?? 0.0)
              .clamp(0.0, 0.05)
              .toDouble(),
      maskStrokes: rawMask is List
          ? rawMask
              .whereType<Map>()
              .map((m) => PhotoMaskStroke.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <PhotoMaskStroke>[],
      maskInverted: json['maskInv'] == true,
      clipBelow: json['clipBelow'] == true,
    );
  }
}

/// The photo document: canvas + layer stack.
class PhotoDoc {
  const PhotoDoc({
    required this.canvasWidth,
    required this.canvasHeight,
    this.backgroundArgb,
    this.cropRect,
    this.straightenDeg = 0.0,
    this.rotateDeg = 0,
    this.layers = const <PhotoLayer>[],
    this.rating = 0,
    this.pick = false,
    this.profile = 'Standard',
  });

  /// The canvas size in pixels — also the full-res export
  /// size (before crop/straighten are applied at export).
  final int canvasWidth;
  final int canvasHeight;

  /// The canvas background; null = transparent.
  final int? backgroundArgb;

  /// Crop as [left, top, right, bottom] canvas fractions;
  /// null = no crop. Applied at export time (Phase 6d).
  final List<double>? cropRect;

  /// Canvas straighten angle in degrees (−15..15), applied at
  /// export time (Phase 6d).
  final double straightenDeg;

  /// Canvas rotation in degrees (0/90/180/270), applied at
  /// export time (Phase 6d).
  final int rotateDeg;

  /// Bottom first, top last.
  final List<PhotoLayer> layers;

  /// Develop culling (Safelight template, 2026-12-13):
  /// 0..5 star rating and the Pick flag, persisted with the
  /// document so they survive reopening the project.
  final int rating;
  final bool pick;

  /// Active develop profile name (Standard/Vivid/Portrait/
  /// Landscape); the grade itself rides a named adjustment
  /// layer, this records which profile is selected.
  final String profile;

  double get aspect =>
      canvasHeight == 0 ? 1.0 : canvasWidth / canvasHeight;

  PhotoDoc copyWith({
    int? canvasWidth,
    int? canvasHeight,
    int? backgroundArgb,
    bool clearBackground = false,
    List<double>? cropRect,
    bool clearCrop = false,
    double? straightenDeg,
    int? rotateDeg,
    List<PhotoLayer>? layers,
    int? rating,
    bool? pick,
    String? profile,
  }) {
    return PhotoDoc(
      canvasWidth: canvasWidth ?? this.canvasWidth,
      canvasHeight: canvasHeight ?? this.canvasHeight,
      backgroundArgb:
          clearBackground ? null : (backgroundArgb ?? this.backgroundArgb),
      cropRect: clearCrop ? null : (cropRect ?? this.cropRect),
      straightenDeg: straightenDeg ?? this.straightenDeg,
      rotateDeg: rotateDeg ?? this.rotateDeg,
      layers: layers ?? this.layers,
      rating: rating ?? this.rating,
      pick: pick ?? this.pick,
      profile: profile ?? this.profile,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'cw': canvasWidth,
      'ch': canvasHeight,
      if (backgroundArgb != null) 'bg': backgroundArgb,
      if (cropRect != null) 'crop': cropRect,
      if (straightenDeg != 0.0) 'straighten': straightenDeg,
      if (rotateDeg != 0) 'rotate': rotateDeg,
      if (rating != 0) 'rating': rating,
      if (pick) 'pick': true,
      if (profile != 'Standard') 'profile': profile,
      'layers': layers.map((l) => l.toJson()).toList(),
    };
  }

  factory PhotoDoc.fromJson(Map<String, Object?> json) {
    final rawLayers = json['layers'];
    final rawCrop = json['crop'];
    return PhotoDoc(
      canvasWidth: (json['cw'] as num?)?.toInt() ?? 1024,
      canvasHeight: (json['ch'] as num?)?.toInt() ?? 1024,
      backgroundArgb: (json['bg'] as num?)?.toInt(),
      cropRect: rawCrop is List
          ? rawCrop.whereType<num>().map((n) => n.toDouble()).toList()
          : null,
      straightenDeg: (json['straighten'] as num?)?.toDouble() ?? 0.0,
      rotateDeg: (json['rotate'] as num?)?.toInt() ?? 0,
      rating: ((json['rating'] as num?)?.toInt() ?? 0).clamp(0, 5),
      pick: json['pick'] == true,
      profile: json['profile'] as String? ?? 'Standard',
      layers: rawLayers is List
          ? rawLayers
              .whereType<Map>()
              .map((m) => PhotoLayer.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <PhotoLayer>[],
    );
  }
}
