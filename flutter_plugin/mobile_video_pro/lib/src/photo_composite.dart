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
    this.qualifier,
    this.qualifierMatte = false,
    this.recolour,
    this.vanish,
    this.blendIf,
    this.autoBlend,
    this.liquify,
    this.warp,
    this.clarity = 0.0,
    this.spatial,
    this.bgErase,
    this.enhancer,
    this.skinRetouch,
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

  /// Adjustment layers: the Qualifier (range mask + scoped
  /// mini-grade, +85) as the flat map QualifierSettings
  /// .toNativeMap builds. When present, the native pass
  /// applies the base [lutCube] first, computes the mask
  /// from the layer's INPUT pixels, blurs the matte, and
  /// blends the mini-grade by it — per-pixel, so matte blur
  /// is exact in preview and export alike. The LUT sent
  /// alongside must therefore EXCLUDE the qualifier (the app
  /// strips it) or it would apply twice.
  final Map<String, Object?>? qualifier;

  /// Render the qualifier's selection as a black-and-white
  /// matte instead of the graded picture (preview only; the
  /// export spec never sets this).
  final bool qualifierMatte;

  /// Adjustment layers: the Recolour dye (+86) as the flat map
  /// RecolourSettings.toNativeMap builds. When present, the
  /// native pass recolours the accumulated stack below toward
  /// the target colour (recolor_tools.py v3 maths), blended by
  /// this layer's mask and the dye's strength — after the base
  /// grade LUT and qualifier, so a layer can grade, qualify
  /// and recolour in one stack position.
  final Map<String, Object?>? recolour;

  /// Adjustment layers: Perspective Stretch (+87) as the
  /// flat map VanishSettings.toNativeMap builds (facade
  /// corners in canvas fractions, extension, mode, feather).
  /// The native pass warps the accumulated stack below along
  /// the pinned plane's homography — after grade, qualifier
  /// and recolour — per-pixel, so preview and export agree.
  final Map<String, Object?>? vanish;

  /// Any layer: Blend If luma-range gating (+86) as the flat
  /// map BlendIfSettings.toNativeMap builds. The native pass
  /// multiplies the layer's effective alpha (bitmap/solid) or
  /// effect weight (adjustment) by the This/Underlying gates.
  /// Absent = off, bit-exact.
  final Map<String, Object?>? blendIf;

  /// Image layers: Auto-Blend (+88) as the flat map
  /// AutoBlendSettings.toNativeMap builds (strength, feather,
  /// toneMatch). When present and strength > 0, the native
  /// pass composites this layer with a distance-feathered
  /// alpha and a boundary-anchored tone correction against
  /// the accumulated stack below (tools/blend_tools.py maths),
  /// per-pixel, so preview and export agree. Absent = the
  /// plain composite, bit-exact.
  final Map<String, Object?>? autoBlend;

  /// Adjustment layers: Liquify / Reshape (+89) as the map
  /// LiquifySettings.toNativeMap builds (strokes: radius as a
  /// fraction of canvas width, strength, flat canvas-fraction
  /// samples [x, y, dx, dy, ...]). The native pass builds the
  /// forward-warp displacement field from the strokes
  /// (tools/warp_tools.py liquify maths) and warps the
  /// accumulated stack below through it — after grade,
  /// qualifier, recolour and vanish — per-pixel, so preview
  /// and export agree; this layer's mask then gates the
  /// warped result against the unwarped stack. Absent = off,
  /// bit-exact.
  final Map<String, Object?>? liquify;

  /// Adjustment layers: Warp (+96) as the map
  /// WarpSettings.toNativeMap builds (mode grid|puppet,
  /// rows/cols, flat canvas-fraction points or pins,
  /// feather). The native pass builds the dense displacement
  /// field (tools/warp_tools.py grid_warp / puppet_warp
  /// maths: bilinear control displacements, or MLS-rigid
  /// pins feathered by the mask interior) and warps the
  /// accumulated stack below through it — last in geometry
  /// order, after vanish and liquify. Grid keeps the usual
  /// mask reveal-gating; for puppet the mask IS the deform
  /// region (outside it byte-identical), so it does not
  /// also gate. Absent = off, bit-exact.
  final Map<String, Object?>? warp;

  /// Adjustment layers: Clarity (+95), 0..1 — midtone local
  /// contrast (tools/clarity_tools.py maths: broad-radius
  /// luma detail, midtone mask, halo guard). The native pass
  /// applies it after the grade LUT and qualifier, before
  /// Recolour — per-pixel with a scale-relative radius
  /// (1.2% of the short side), so preview and export agree.
  /// 0 = off, bit-exact; the key is omitted then.
  final double clarity;
  /// Full spatial grade map (texture/dehaze/glow/vignette/
  /// grain/detail, signed) — native CPU spatial pass.
  final Map<String, Object?>? spatial;

  /// Adjustment layers: Background Eraser (+95) as the flat
  /// map BgEraseSettings.toNativeMap builds (tolerance,
  /// contiguous, sampleX/sampleY canvas fractions, feather).
  /// The native pass recovers per-pixel alpha against the
  /// sampled background colour (bg_eraser_tools.py maths)
  /// and un-blends the foreground — after grade, qualifier,
  /// clarity and recolour, before vanish/liquify geometry.
  /// Absent = off, bit-exact.
  final Map<String, Object?>? bgErase;

  /// Adjustment layers: Enhancer (+96) as the flat map
  /// EnhancerSettings.toNativeMap builds (strength +
  /// modelPath, the decoded cache path of the bundled
  /// MobileEnhanceNet ONNX). The native pass tiles the
  /// 512x512 model over the accumulated stack below with
  /// feathered overlap, blends by strength, and gates on
  /// sharpness (effective strength halves until the blend
  /// is no softer than the original) — after grade and
  /// qualifier, before Clarity, so Clarity can add bite
  /// back over the restored picture. A missing/unreadable
  /// model file no-ops safely. Absent = off, bit-exact.
  final Map<String, Object?>? enhancer;

  /// Adjustment layers: Skin Retouch (+98) as the flat map
  /// SkinRetouchSettings.toNativeMap builds (strength +
  /// detailKeep). The native pass locates the face from a
  /// classical skin-cluster blob,
  /// then applies tools/skin_retouch_tools.py's two-scale
  /// Lab frequency separation (pore detail kept, tone layer
  /// corrected, mean skin colour preserved) inside a
  /// skin-weighted face mask — after grade and qualifier,
  /// before Clarity. No face / missing model = identity.
  /// Absent = off, bit-exact.
  final Map<String, Object?>? skinRetouch;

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
      if (qualifier != null) 'qualifier': qualifier,
      if (qualifierMatte) 'qualifierMatte': true,
      if (recolour != null) 'recolour': recolour,
      if (vanish != null) 'vanish': vanish,
      if (blendIf != null) 'blendIf': blendIf,
      if (autoBlend != null) 'autoBlend': autoBlend,
      if (liquify != null) 'liquify': liquify,
      if (warp != null) 'warp': warp,
      if (clarity != 0) 'clarity': clarity,
      if (spatial != null) 'spatial': spatial,
      if (bgErase != null) 'bgErase': bgErase,
      if (enhancer != null) 'enhancer': enhancer,
      if (skinRetouch != null) 'skinRetouch': skinRetouch,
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
