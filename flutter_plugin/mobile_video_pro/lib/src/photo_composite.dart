import 'native_media.dart';

/// One layer of a photo composite (Phase 6, Photo Editor),
/// mirroring the native `compositePhoto` contract. Layers are
/// passed bottom-to-top; transforms are canvas fractions so the
/// same spec renders the small screen preview and the
/// full-resolution export.
class PhotoCompositeLayer {
  const PhotoCompositeLayer({
    required this.kind,
    this.path,
    this.colorArgb,
    this.opacity = 1.0,
    this.blendMode = 'normal',
    this.maskPath,
    this.maskInverted = false,
    this.cx = 0.5,
    this.cy = 0.5,
    this.widthFrac = 1.0,
    this.rotationDeg = 0.0,
    this.flipH = false,
    this.flipV = false,
    this.lutCube,
    this.lutSize,
  });

  /// 'image' | 'solid' | 'adjustment'. Text and shape layers
  /// arrive as 'image' — the app rasterizes them to PNGs first
  /// (fonts live in Flutter), with their transform baked in and
  /// an identity transform here.
  final String kind;

  /// Image layers: the bitmap file.
  final String? path;

  /// Solid layers: the flat ARGB colour.
  final int? colorArgb;

  final double opacity;

  /// normal | multiply | screen | overlay | soft-light |
  /// hard-light | darken | lighten | difference | addition.
  final String blendMode;

  /// Optional mask PNG (alpha = reveal), canvas-sized.
  final String? maskPath;
  final bool maskInverted;

  /// Image placement: centre in canvas fractions, width as a
  /// fraction of the canvas width (aspect preserved).
  final double cx;
  final double cy;
  final double widthFrac;
  final double rotationDeg;
  final bool flipH;
  final bool flipV;

  /// Adjustment layers: the grade LUT cube (see grade.dart's
  /// buildGradeLut layout) and its edge size.
  final List<int>? lutCube;
  final int? lutSize;

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'kind': kind,
      if (path != null) 'path': path,
      if (colorArgb != null) 'colorArgb': colorArgb,
      'opacity': opacity,
      'blendMode': blendMode,
      if (maskPath != null) 'maskPath': maskPath,
      'maskInverted': maskInverted,
      'cx': cx,
      'cy': cy,
      'widthFrac': widthFrac,
      'rotationDeg': rotationDeg,
      'flipH': flipH,
      'flipV': flipV,
      if (lutCube != null) 'lutCube': lutCube,
      if (lutSize != null) 'lutSize': lutSize,
    };
  }
}

/// Renders [layers] (bottom-to-top) onto a [canvasWidth] x
/// [canvasHeight] canvas over [backgroundArgb] (null =
/// transparent) and writes the result to [outputPath] as PNG
/// (keeps alpha) or JPG (transparency flattened onto white).
/// [crop] ([left, top, right, bottom] canvas fractions),
/// [straightenDeg] and [rotateDeg] are export-time canvas
/// geometry, applied natively after the stack renders.
/// Returns the written path.
Future<String> compositePhotoNative({
  required int canvasWidth,
  required int canvasHeight,
  required int? backgroundArgb,
  required List<PhotoCompositeLayer> layers,
  required String outputPath,
  String format = 'png',
  int quality = 92,
  List<double>? crop,
  double straightenDeg = 0.0,
  int rotateDeg = 0,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'compositePhoto',
    <String, Object?>{
      'canvasWidth': canvasWidth,
      'canvasHeight': canvasHeight,
      if (backgroundArgb != null) 'backgroundArgb': backgroundArgb,
      'layers': layers.map((l) => l.toMap()).toList(),
      'outputPath': outputPath,
      'format': format,
      'quality': quality,
      if (crop != null) 'crop': crop,
      if (straightenDeg != 0.0) 'straightenDeg': straightenDeg,
      if (rotateDeg != 0) 'rotateDeg': rotateDeg,
    },
  );
  if (raw is! Map) {
    throw StateError('compositePhoto returned no result.');
  }
  final Object? path = raw['path'];
  if (path is! String || path.isEmpty) {
    throw StateError('compositePhoto returned no path.');
  }
  return path;
}
