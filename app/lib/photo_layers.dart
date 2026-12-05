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
    this.grade,
    this.maskStrokes = const <PhotoMaskStroke>[],
    this.maskInverted = false,
  });

  final String id;
  final String name;

  /// image | text | shape | adjustment | solid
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

  /// Shape layers: 'rect' | 'ellipse'.
  final String? shapeKind;

  /// Adjustment layers: the grade applied to everything below.
  final GradeSettings? grade;

  final List<PhotoMaskStroke> maskStrokes;
  final bool maskInverted;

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
    GradeSettings? grade,
    bool clearGrade = false,
    List<PhotoMaskStroke>? maskStrokes,
    bool? maskInverted,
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
      grade: clearGrade ? null : (grade ?? this.grade),
      maskStrokes: maskStrokes ?? this.maskStrokes,
      maskInverted: maskInverted ?? this.maskInverted,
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
      if (grade != null) 'grade': grade!.toJson(),
      if (maskStrokes.isNotEmpty)
        'mask': maskStrokes.map((s) => s.toJson()).toList(),
      if (maskInverted) 'maskInv': true,
    };
  }

  factory PhotoLayer.fromJson(Map<String, Object?> json) {
    final rawMask = json['mask'];
    final rawGrade = json['grade'];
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
      grade: rawGrade is Map
          ? GradeSettings.fromJson(
              Map<String, dynamic>.from(
                  rawGrade.map((k, v) => MapEntry(k.toString(), v))))
          : null,
      maskStrokes: rawMask is List
          ? rawMask
              .whereType<Map>()
              .map((m) => PhotoMaskStroke.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <PhotoMaskStroke>[],
      maskInverted: json['maskInv'] == true,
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
