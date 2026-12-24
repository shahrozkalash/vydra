import 'dart:async';

import 'package:flutter/services.dart';

/// Colour statistics of one still image, computed natively —
/// the input the app's Auto Grade heuristic turns into a
/// starting grade. All values are in 0..1 space: channel means,
/// luma percentiles from a 256-bin histogram, and mean HSV-style
/// saturation (max−min)/max averaged over the sampled pixels.
class FrameAnalysis {
  const FrameAnalysis({
    required this.meanR,
    required this.meanG,
    required this.meanB,
    required this.medianLuma,
    required this.p5Luma,
    required this.p95Luma,
    required this.meanSaturation,
  });

  final double meanR;
  final double meanG;
  final double meanB;
  final double medianLuma;
  final double p5Luma;
  final double p95Luma;
  final double meanSaturation;

  static FrameAnalysis? fromMap(Object? value) {
    if (value is! Map) return null;
    double read(String key) {
      final Object? v = value[key];
      return v is num ? v.toDouble() : 0.0;
    }

    return FrameAnalysis(
      meanR: read('meanR'),
      meanG: read('meanG'),
      meanB: read('meanB'),
      medianLuma: read('medianLuma'),
      p5Luma: read('p5Luma'),
      p95Luma: read('p95Luma'),
      meanSaturation: read('meanSaturation'),
    );
  }
}

/// The spatial grade parameters a LUT cannot express
/// (grade round 2): vignette, grain, clarity, noise reduction
/// and sharpen as 0..1 amounts, perspective tilts in −1..1, and
/// an optional mask-blur region. The SAME spec drives the
/// native GL grade pass at export (NativeMedia.kt) and the CPU
/// spatial still pass in preview (MobileVideoProPlugin.kt) —
/// the two implementations share one math spec, documented in
/// both places: neighbour-blur based local contrast (clarity),
/// unsharp masking (sharpen), radial darkening (vignette, the
/// toolbox's 1 − v·0.85·r^2.3 falloff clamped at 0.05), seeded
/// hash grain (the toolbox's midtone-weighted luminance grain,
/// deterministic per frame position), a corner-pin homography
/// (perspective), and a feathered region blur (mask).
///
/// The Color Studio fix rounds (2026-12-09) replace the old
/// bounded neighbour blend for noise reduction with the
/// toolbox's three-parameter NR (color_grade.py's
/// _apply_noise_reduction): a bilateral filter on Y in YCrCb
/// whose sigmaColor Detail maps, chroma Gaussian smoothing
/// with the luminance chroma floor max(color,
/// 0.75·luminance) — carried here as [nrLuminance], [nrColor],
/// [nrDetail] alongside the legacy [noiseReduction] key (which
/// now mirrors the effective luminance) — and add the
/// toolbox's shadow chroma guard ([shadowGuard], the
/// coherence-gated deep-shadow chroma suppressor) to both
/// passes.
class GradeSpatial {
  const GradeSpatial({
    this.vignette = 0,
    this.grain = 0,
    this.clarity = 0,
    this.noiseReduction = 0,
    this.nrLuminance = 0,
    this.nrColor = 0,
    this.nrDetail = 0.5,
    this.shadowGuard = 0,
    this.sharpen = 0,
    this.sharpenRadius = 1.0,
    this.sharpenDetail = 0.25,
    this.sharpenMasking = 0,
    this.caRed = 0,
    this.caBlue = 0,
    this.texture = 0,
    this.dehaze = 0,
    this.glow = 0,
    this.defringe = 0,
    this.nrAuto = 0,
    this.polish = 0,
    this.vignetteMidpoint = 0.5,
    this.vignetteFeather = 0.5,
    this.vignetteRoundness = 0,
    this.grainSize = 0.25,
    this.grainRoughness = 0.5,
    this.perspectiveH = 0,
    this.perspectiveV = 0,
    this.mask,
  });

  final double vignette;
  final double grain;
  final double clarity;

  /// Legacy single NR amount; now mirrors [nrLuminance].
  final double noiseReduction;

  /// Split NR (fix rounds): luminance / color strengths
  /// 0..1 and detail 0..1 (toolbox neutral 0.5).
  final double nrLuminance;
  final double nrColor;
  final double nrDetail;

  /// Shadow chroma guard strength 0..1 (the toolbox's
  /// shadow_guard; the app sends its default 1.0 whenever the
  /// spatial pass runs).
  final double shadowGuard;

  final double sharpen;

  /// Sharpen Radius (px at 1080 long edge) / Detail / Masking
  /// and radial CA Red/Blue (-1..1), 2026-12-25.
  final double sharpenRadius;
  final double sharpenDetail;
  final double sharpenMasking;
  final double caRed;
  final double caBlue;

  /// Effects/optics amounts the native passes consume; these
  /// were missing from this spec, so texture/dehaze/glow/
  /// defringe/auto-NR never reached the native grade pass
  /// through GradeSpatial (fixed 2026-12-25).
  final double texture;
  final double dehaze;
  final double glow;
  final double defringe;
  final double nrAuto;
  final double polish;
  final double vignetteMidpoint;
  final double vignetteFeather;
  final double vignetteRoundness;
  final double grainSize;
  final double grainRoughness;
  final double perspectiveH;
  final double perspectiveV;
  final MaskBlurSpec? mask;

  /// Builds a spec from the flat map the app's project model
  /// produces (GradeSettings.spatialParams). Null when the map
  /// is null — nothing spatial is active.
  static GradeSpatial? fromMap(Map<String, Object?>? map) {
    if (map == null) return null;
    double read(String key) {
      final Object? v = map[key];
      return v is num ? v.toDouble() : 0.0;
    }

    final Object? maskRaw = map['mask'];
    return GradeSpatial(
      vignette: read('vignette'),
      grain: read('grain'),
      clarity: read('clarity'),
      noiseReduction: read('noiseReduction'),
      nrLuminance:
          map['nrLuminance'] is num ? read('nrLuminance') : read('noiseReduction'),
      nrColor: read('nrColor'),
      nrDetail: map['nrDetail'] is num ? read('nrDetail') : 0.5,
      shadowGuard: read('shadowGuard'),
      sharpen: read('sharpen'),
      sharpenRadius:
          map['sharpenRadius'] is num ? read('sharpenRadius') : 1.0,
      sharpenDetail:
          map['sharpenDetail'] is num ? read('sharpenDetail') : 0.25,
      sharpenMasking: read('sharpenMasking'),
      caRed: read('caRed'),
      caBlue: read('caBlue'),
      texture: read('texture'),
      dehaze: read('dehaze'),
      glow: read('glow'),
      defringe: read('defringe'),
      nrAuto: read('nrAuto'),
      polish: read('polish'),
      vignetteMidpoint: map['vignetteMidpoint'] is num
          ? read('vignetteMidpoint')
          : 0.5,
      vignetteFeather:
          map['vignetteFeather'] is num ? read('vignetteFeather') : 0.5,
      vignetteRoundness: read('vignetteRoundness'),
      grainSize: map['grainSize'] is num ? read('grainSize') : 0.25,
      grainRoughness:
          map['grainRoughness'] is num ? read('grainRoughness') : 0.5,
      perspectiveH: read('perspectiveH'),
      perspectiveV: read('perspectiveV'),
      mask: maskRaw is Map
          ? MaskBlurSpec.fromMap(maskRaw.cast<String, Object?>())
          : null,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        'vignette': vignette,
        'grain': grain,
        'clarity': clarity,
        'noiseReduction': noiseReduction,
        'nrLuminance': nrLuminance,
        'nrColor': nrColor,
        'nrDetail': nrDetail,
        'shadowGuard': shadowGuard,
        'sharpen': sharpen,
        'sharpenRadius': sharpenRadius,
        'sharpenDetail': sharpenDetail,
        'sharpenMasking': sharpenMasking,
        'caRed': caRed,
        'caBlue': caBlue,
        'texture': texture,
        'dehaze': dehaze,
        'glow': glow,
        'defringe': defringe,
        'nrAuto': nrAuto,
        'polish': polish,
        'vignetteMidpoint': vignetteMidpoint,
        'vignetteFeather': vignetteFeather,
        'vignetteRoundness': vignetteRoundness,
        'grainSize': grainSize,
        'grainRoughness': grainRoughness,
        'perspectiveH': perspectiveH,
        'perspectiveV': perspectiveV,
        if (mask != null) 'mask': mask!.toMap(),
      };
}

/// One mask-blur region for the grade passes: a rectangle or
/// oval of the frame ([x]/[y] top-left, [w]/[h] size, all frame
/// fractions, y down) blurred with a feathered edge. [feather]
/// and [strength] are 0..1.
class MaskBlurSpec {
  const MaskBlurSpec({
    required this.shape,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.feather,
    required this.strength,
    this.mode = 'mask',
  });

  final String shape;
  final double x;
  final double y;
  final double w;
  final double h;
  final double feather;
  final double strength;

  /// 'mask' blurs inside; 'lens' keeps the region sharp and
  /// disc-blurs outside it (bokeh). 2026-12-25.
  final String mode;

  static MaskBlurSpec fromMap(Map<String, Object?> map) {
    double read(String key) {
      final Object? v = map[key];
      return v is num ? v.toDouble() : 0.0;
    }

    return MaskBlurSpec(
      shape: map['shape'] as String? ?? 'rect',
      x: read('x'),
      y: read('y'),
      w: read('w'),
      h: read('h'),
      feather: read('feather'),
      strength: read('strength'),
      mode: map['mode'] as String? ?? 'mask',
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        'shape': shape,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        'feather': feather,
        'strength': strength,
        'mode': mode,
      };
}

/// Colour scopes data for one still (grade round 2): per-column
/// histograms the app paints its waveform + RGB parade from.
/// [columns] vertical slices of the frame; [lumaBins] bins per
/// column for the luma waveform and [channelBins] per column
/// per channel for the parade. Histograms are flat lists in
/// column-major order (index = column × bins + bin), counts
/// normalised to 0..255 by the native side.
class ScopesData {
  const ScopesData({
    required this.columns,
    required this.lumaBins,
    required this.channelBins,
    required this.lumaHist,
    required this.rHist,
    required this.gHist,
    required this.bHist,
  });

  final int columns;
  final int lumaBins;
  final int channelBins;
  final List<int> lumaHist;
  final List<int> rHist;
  final List<int> gHist;
  final List<int> bHist;

  static ScopesData? fromMap(Object? value) {
    if (value is! Map) return null;
    List<int> readList(String key) {
      final Object? v = value[key];
      if (v is List) {
        return v.map((Object? e) => e is num ? e.toInt() : 0).toList();
      }
      return const <int>[];
    }

    int readInt(String key) {
      final Object? v = value[key];
      return v is num ? v.toInt() : 0;
    }

    final ScopesData data = ScopesData(
      columns: readInt('columns'),
      lumaBins: readInt('lumaBins'),
      channelBins: readInt('channelBins'),
      lumaHist: readList('lumaHist'),
      rHist: readList('rHist'),
      gHist: readList('gHist'),
      bHist: readList('bHist'),
    );
    if (data.columns <= 0 || data.lumaHist.isEmpty) return null;
    return data;
  }
}

/// The colour-grade still pipeline (M3): the same 3D LUT the
/// export applies through Media3, applied natively to still
/// images on disk so the editor's preview shows exactly the
/// grade the export will produce — a graded frame at the
/// playhead, and graded filmstrip thumbnails in a batch.
///
/// The LUT transport matches ExportConfig: [lutCube] holds
/// [lutSize]³ packed ARGB ints in R-major order
/// (index = (r × size + g) × size + b). Native applies it with
/// trilinear interpolation and writes JPEG copies into the
/// plugin cache; the returned list mirrors the input list, with
/// null where an image could not be graded.
///
/// Android only for now: the iOS build answers with a typed
/// `grade_not_supported` PlatformException (its export refuses
/// a LUT the same way).
class MobileVideoGrade {
  MobileVideoGrade._();

  static const MethodChannel _channel =
      MethodChannel('mobile_video_pro/export');

  /// Grades each image in [imagePaths] through the LUT and
  /// returns the graded copies' paths (null per failed image).
  /// Throws a [PlatformException] for a malformed LUT or when
  /// the platform build has no grade pipeline.
  static Future<List<String?>> applyLutToImages({
    required List<String> imagePaths,
    required List<int> lutCube,
    required int lutSize,
    GradeSpatial? spatial,
  }) async {
    final Object? raw = await _channel.invokeMethod<Object?>(
      'applyLutToImages',
      <String, Object?>{
        'imagePaths': imagePaths,
        'lutCube': lutCube,
        'lutSize': lutSize,
        if (spatial != null) 'spatial': spatial.toMap(),
      },
    );
    if (raw is List) {
      return raw
          .map((Object? e) => e is String ? e : null)
          .toList(growable: false);
    }
    return List<String?>.filled(imagePaths.length, null);
  }

  /// Computes the colour statistics of the image at [imagePath]
  /// natively (stride-sampled, so full-resolution photos are
  /// cheap). Returns null when the platform answers with
  /// something unparseable; throws a [PlatformException] when
  /// the image cannot be read or the build has no pipeline.
  static Future<FrameAnalysis?> analyzeImage(String imagePath) async {
    final Object? raw = await _channel.invokeMethod<Object?>(
      'analyzeImage',
      <String, Object?>{'imagePath': imagePath},
    );
    return FrameAnalysis.fromMap(raw);
  }

  /// Computes the colour scopes payload for the image at
  /// [imagePath]: per-column luma and RGB histograms (96
  /// columns) the app's Color Scopes panel paints its waveform
  /// and RGB parade from — the data form of the toolbox's
  /// color_scopes.py renders. Returns null when the platform
  /// answers with something unparseable; throws a
  /// [PlatformException] when the image cannot be read or the
  /// build has no pipeline (iOS: `scopes_not_supported`).
  static Future<ScopesData?> analyzeScopes(String imagePath) async {
    final Object? raw = await _channel.invokeMethod<Object?>(
      'analyzeScopes',
      <String, Object?>{'imagePath': imagePath},
    );
    return ScopesData.fromMap(raw);
  }
}
