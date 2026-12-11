import 'package:flutter/services.dart';

import 'grade.dart';

/// Native (non-Media3) media passes that step around two hard
/// limits of the Media3 1.5.1 Transformer pipeline, verified in
/// the M2 close-out round: the transformer has NO reverse API at
/// all, and its Composition has NO timed picture-in-picture path
/// for overlay video. Both passes here are plain Android
/// MediaCodec/MediaExtractor/MediaMuxer work (the composite pass
/// renders through OpenGL ES), used ONLY for the step Media3
/// cannot do — everything else still exports through Media3.
///
/// iOS refuses both methods with typed errors
/// (`reverse_not_supported` / `composite_not_supported`): the
/// iOS build is parked and the app does not offer these flows
/// there.
///
/// Progress for these passes arrives on the shared
/// `mobile_video_pro/progress` event channel (the same channel
/// the exporter uses), as events carrying the caller-supplied
/// `operationId` as their `jobId`, a `phase` of `'reverse'`,
/// `'composite'`, `'grade'`, `'motionblur'` or `'stabilize'`,
/// and a `progress` fraction in 0..1. Callers that only care
/// about completion can ignore the events entirely.
///
/// Grade round 2 adds three passes to this family:
///  - [gradeVideo]: the spatial GL grade pass (vignette, grain,
///    clarity, noise reduction, sharpen, perspective, mask
///    blur) — an 8-bit SDR OpenGL render like the composite
///    pass, run over a finished Media3 export.
///  - [motionBlurClip] / [stabilizeClip]: per-clip PRE-RENDERS
///    in the reverse family (MediaCodec decode → process →
///    encode, span capped at 60 s, 1080p long-side cap), whose
///    derived files replace a clip's effective source.
class MobileVideoNative {
  static const _methods = MethodChannel('mobile_video_pro/export');

  /// Raw channel access for the top-level audio helpers in this
  /// file (processAudio / analyzeBeats / blendAudio).
  static Future<Object?> invokeRaw(
    String method,
    Map<String, Object?> arguments,
  ) {
    return _methods.invokeMethod<Object?>(method, arguments);
  }

  /// Renders the span [startMs, endMs) of the video at
  /// [sourcePath] BACKWARDS into a new MP4 and returns its
  /// description. The output lives in the app's cache directory
  /// (`reversed/`), keyed by the source plus the span, so asking
  /// for the same span of the same file again is a cache hit and
  /// returns immediately.
  ///
  /// The derived file spans exactly the requested range: its own
  /// timeline is [0, endMs - startMs), frame 0 is the source's
  /// last frame of the span, and its audio (when the source has
  /// an audio track the native side can reverse) is the span's
  /// audio reversed sample by sample. When the audio cannot be
  /// reversed, the file is video-only and
  /// [ReverseResult.audioReversed] is false — the caller must
  /// surface that, never hide it.
  ///
  /// Caps, enforced natively with typed errors (never a silent
  /// truncation): the span must be at most 60 seconds
  /// (`reverse_span_too_long`); the render runs at the source's
  /// own resolution up to 1080p on the long side (downscaled
  /// beyond that, aspect preserved).
  static Future<ReverseResult> reverseClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'reverseClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'operationId': operationId,
      },
    );
    if (raw is! Map) {
      throw StateError('Native reverse returned no result.');
    }
    final Map<Object?, Object?> result = raw;
    return ReverseResult(
      path: result['path'] as String? ?? '',
      durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
      width: (result['width'] as num?)?.toInt() ?? 0,
      height: (result['height'] as num?)?.toInt() ?? 0,
      audioReversed: result['audioReversed'] as bool? ?? false,
    );
  }

  /// Renders the span [startMs, endMs) of [sourcePath] through
  /// a SPEED CURVE (Curves & Time, Phase B): [points] are
  /// {atMs, speed} control points on the span's own clock
  /// (speed 0.1×–10×, smoothstep-interpolated); the output's
  /// duration is the integral of 1/speed over the span, which
  /// the result's durationMs reports exactly. The output is
  /// VIDEO-ONLY — a varying curve cannot retime the sound
  /// honestly, so [PreRenderResult.audioCopied] is always
  /// false and the app says so before applying. Same caps as
  /// the other pre-renders: span at most 60 s
  /// (`speed_span_too_long`), 1080p long-side cap, cached by
  /// source + span + points. Progress phase: 'speedcurve'.
  /// iOS refuses with `speedcurve_not_supported`.
  static Future<PreRenderResult> speedRemapClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required List<Map<String, Object?>> points,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'speedRemapClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'points': points,
        'operationId': operationId,
      },
    );
    return PreRenderResult.fromRaw(raw, 'speed curve');
  }

  /// Composites overlay videos over the finished base video at
  /// [basePath] and writes the result to [outputPath]: each
  /// overlay is drawn as a textured quad at its rectangle for
  /// exactly its window on the base's (edit) clock, sampled from
  /// its own source in-point. Overlays draw in list order, so a
  /// later entry paints over an earlier one — callers pass them
  /// lowest track first, highest track last, matching the app's
  /// preview stacking. The base's AUDIO track is copied through
  /// untouched (sample copy, no re-encode); only the video is
  /// re-rendered, at the base's own dimensions.
  ///
  /// The render is an 8-bit SDR OpenGL pass: an HDR base comes
  /// out SDR. The app states that on its Export card whenever
  /// overlays are composited.
  /// Runs the spatial grade pass over the finished video at
  /// [inputPath] and writes the graded result to [outputPath]:
  /// the [spatial] operations (vignette, grain, clarity, noise
  /// reduction, sharpen, perspective tilt, mask blur) applied
  /// per frame by an OpenGL shader pass, with the input's audio
  /// copied through untouched. The render is an 8-bit SDR pass
  /// (like the composite pass): an HDR input comes out SDR,
  /// which the app states on its Export card whenever the pass
  /// runs. iOS refuses with `grade_not_supported`.
  static Future<void> gradeVideo({
    required String inputPath,
    required String outputPath,
    required GradeSpatial spatial,
    required String operationId,
  }) async {
    await _methods.invokeMethod<Object?>(
      'gradeVideo',
      <String, Object?>{
        'inputPath': inputPath,
        'outputPath': outputPath,
        'operationId': operationId,
        'spatial': spatial.toMap(),
      },
    );
  }

  /// Renders a motion-blurred copy of the span
  /// [startMs, endMs) of [sourcePath]: each output frame blends
  /// its neighbouring frames over a window set by [shutter]
  /// (0..100 — the shutter-angle idea in bounded form: 100
  /// blends ±4 frames at 30 fps scale). The derived file spans
  /// exactly the requested range on its own 0-based clock and
  /// keeps the span's audio (copied, not re-timed); it lives in
  /// the app cache (`motionblur/`), keyed by source + span +
  /// shutter, so re-applying the same settings is a cache hit.
  /// Caps, enforced natively with typed errors: span at most
  /// 60 s (`prerender_span_too_long`), 1080p long-side cap.
  /// iOS refuses with `motionblur_not_supported`.
  static Future<PreRenderResult> motionBlurClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required int shutter,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'motionBlurClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'shutter': shutter,
        'operationId': operationId,
      },
    );
    return PreRenderResult.fromRaw(raw, 'motion blur');
  }

  /// Renders a stabilised copy of the span [startMs, endMs) of
  /// [sourcePath]: frame-to-frame translation is estimated on
  /// downscaled greyscale frames (bounded SAD search), the
  /// camera path is smoothed with a moving average, and frames
  /// are re-rendered with compensating offsets sampled from a
  /// slightly inset (cropped) window. TRANSLATION ONLY: no
  /// rotation, scale, or rolling-shutter correction — the app
  /// says so in the panel. Same span/size caps and cache
  /// behaviour as [motionBlurClip] (cache dir `stabilized/`).
  /// iOS refuses with `stabilize_not_supported`.
  static Future<PreRenderResult> stabilizeClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'stabilizeClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'operationId': operationId,
      },
    );
    return PreRenderResult.fromRaw(raw, 'stabilize');
  }

  static Future<void> compositeOverlays({
    required String basePath,
    required String outputPath,
    required List<CompositeOverlay> overlays,
    required String operationId,
    List<Map<String, Object?>> particles = const <Map<String, Object?>>[],
    Map<String, Object?>? split,
    List<Map<String, Object?>> transitions =
        const <Map<String, Object?>>[],
    List<Map<String, Object?>> fx = const <Map<String, Object?>>[],
    List<Map<String, Object?>> clipTransforms =
        const <Map<String, Object?>>[],
  }) async {
    await _methods.invokeMethod<Object?>(
      'compositeOverlays',
      <String, Object?>{
        'basePath': basePath,
        'outputPath': outputPath,
        'operationId': operationId,
        'overlays': overlays
            .map((CompositeOverlay o) => o.toMap())
            .toList(),
        if (particles.isNotEmpty) 'particles': particles,
        if (split != null) 'split': split,
        if (transitions.isNotEmpty) 'transitions': transitions,
        if (fx.isNotEmpty) 'fx': fx,
        if (clipTransforms.isNotEmpty)
          'clipTransforms': clipTransforms,
      },
    );
  }

  /// Renders an Auto Follow copy of the span [startMs, endMs)
  /// of [sourcePath]: the moving-subject centroid is estimated
  /// per sampled frame (frame-difference centroid on
  /// downscaled frames), the path is smoothed, and the clip is
  /// re-rendered as a crop-follow reframe at the aspect
  /// [aspectW]:[aspectH] — translation and zoom only; the crop
  /// window never samples outside the source frame. A
  /// [PreRenderResult] like the other pre-renders (cache dir
  /// `follow/`). Progress phase: 'follow'. iOS refuses with
  /// `follow_not_supported`.
  static Future<PreRenderResult> followClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required int aspectW,
    required int aspectH,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'followClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'aspectW': aspectW,
        'aspectH': aspectH,
        'operationId': operationId,
      },
    );
    return PreRenderResult.fromRaw(raw, 'auto follow');
  }

  /// Tracks a template around the point ([pointX], [pointY]
  /// frame fractions) across the span [startMs, endMs) of
  /// [sourcePath] (SAD template search on downscaled grey,
  /// like the stabiliser's estimator) and returns the path:
  /// one {tMs, dx, dy} per decoded frame, tMs on the span's own
  /// 0-based clock, dx/dy frame-fraction offsets from the
  /// point's start position. Throws a PlatformException with
  /// code `track_lost` when the template match degrades past
  /// the confidence bound — never a fabricated path. Progress
  /// phase: 'track'. iOS refuses with `track_not_supported`.
  static Future<List<Map<String, Object?>>> trackPoint({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required double pointX,
    required double pointY,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'trackPoint',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'pointX': pointX,
        'pointY': pointY,
        'operationId': operationId,
      },
    );
    if (raw is! Map) {
      throw StateError('Native track returned no result.');
    }
    final List<dynamic> points =
        (raw['path'] as List<dynamic>?) ?? <dynamic>[];
    return points
        .map(
          (dynamic e) => (e as Map<dynamic, dynamic>).map(
            (dynamic k, dynamic v) =>
                MapEntry<String, Object?>(k.toString(), v),
          ),
        )
        .toList();
  }

  /// Renders a Finder cutout copy of the span [startMs, endMs)
  /// of [sourcePath]: the on-device MobileSubjectNet model at
  /// [modelPath] (input `frame_and_hint` [1,4,512,512] — RGB
  /// 0..1 plus an all-zero hint channel, i.e. SUBJECT mode;
  /// output `mask_logits`, sigmoid > 0.5 = subject) runs per
  /// frame. Mode 'subject' keeps the subject over the solid
  /// [bgColorArgb]; mode 'background' strongly blurs the
  /// subject region out of the frame. Per-frame inference is
  /// SLOW. A [PreRenderResult] like the other pre-renders
  /// (cache dir `cutout/`). Progress phase: 'cutout'. iOS
  /// refuses with `cutout_not_supported`.
  static Future<PreRenderResult> cutoutClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String modelPath,
    required String mode,
    required int bgColorArgb,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'cutoutClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'modelPath': modelPath,
        'mode': mode,
        'bgColorArgb': bgColorArgb,
        'operationId': operationId,
      },
    );
    return PreRenderResult.fromRaw(raw, 'cutout');
  }

  /// Renders a TRANSPARENT Finder cutout of the span
  /// [startMs, endMs) of [sourcePath] (Batch-2): the same
  /// per-frame MobileSubjectNet inference as [cutoutClip],
  /// but the render is a PAIR of frame-synced files — the
  /// colour file (the span's own colours, its audio copied
  /// through like the other cutout modes) and a grayscale
  /// MASK VIDEO (white = subject, the same soft edge band the
  /// other modes blend over). Both files are encoded from the
  /// same decoded frames on the same frame clock, so a
  /// consumer sampling them together (the export's composite
  /// pass, via an overlay entry's mask) keeps only the
  /// subject with real transparency. Same caps as the other
  /// pre-renders: span at most 60 s, 1080p long-side cap,
  /// cached by source + span (cache dir `cutoutalpha/`).
  /// Progress phase: 'cutoutalpha'. iOS refuses with
  /// `cutout_alpha_not_supported`.
  static Future<AlphaCutoutResult> cutoutAlphaClip({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String modelPath,
    required String operationId,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'cutoutAlphaClip',
      <String, Object?>{
        'sourcePath': sourcePath,
        'startMs': startMs,
        'endMs': endMs,
        'modelPath': modelPath,
        'operationId': operationId,
      },
    );
    if (raw is! Map) {
      throw StateError('Native transparent cutout returned no result.');
    }
    final Map<Object?, Object?> result = raw;
    return AlphaCutoutResult(
      path: result['path'] as String? ?? '',
      maskPath: result['maskPath'] as String? ?? '',
      durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
      width: (result['width'] as num?)?.toInt() ?? 0,
      height: (result['height'] as num?)?.toInt() ?? 0,
      audioCopied: result['audioCopied'] as bool? ?? false,
    );
  }

  /// Runs the Finder model on ONE image file and writes a
  /// grayscale subject-mask PNG (white = subject) at
  /// [outputPath], at the image's own size (long side capped
  /// natively at 1080). Phase D: the seed for the brush
  /// cutout and the Blur Face flow. Throws a
  /// [PlatformException] on failure — callers fall back to
  /// hand-painted strokes, never to a guessed mask.
  static Future<void> subjectMaskStill({
    required String imagePath,
    required String modelPath,
    required String outputPath,
  }) async {
    await _methods.invokeMethod<Object?>(
      'subjectMaskStill',
      <String, Object?>{
        'imagePath': imagePath,
        'modelPath': modelPath,
        'outputPath': outputPath,
      },
    );
  }

  /// Renders ONE keyed still for the Chroma Key panel's
  /// preview: the overlay frame at [overlayTimeMs] keyed
  /// against [keyColorArgb] / [keyTolerance] on the CPU and
  /// composited over the base frame at [baseTimeMs], drawn at
  /// the pixel rectangle ([x], [y], [width], [height]) of the
  /// base frame (top-left, y down — the composite pass's
  /// coordinates). Returns the PNG's path. The live PiP preview
  /// cannot be shader-keyed in Flutter; this still is the
  /// honest preview of the same keying math the export runs.
  /// iOS refuses with `keyed_still_not_supported`.
  static Future<String> keyedStillPreview({
    required String basePath,
    required int baseTimeMs,
    required String overlayPath,
    required int overlayTimeMs,
    required int keyColorArgb,
    required int keyTolerance,
    required double x,
    required double y,
    required double width,
    required double height,
  }) async {
    final Object? raw = await _methods.invokeMethod<Object?>(
      'keyedStillPreview',
      <String, Object?>{
        'basePath': basePath,
        'baseTimeMs': baseTimeMs,
        'overlayPath': overlayPath,
        'overlayTimeMs': overlayTimeMs,
        'keyColorArgb': keyColorArgb,
        'keyTolerance': keyTolerance,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
      },
    );
    if (raw is! Map) {
      throw StateError('Native keyed still returned no result.');
    }
    return raw['path'] as String? ?? '';
  }
}

/// The outcome of a pre-render pass ([MobileVideoNative.motionBlurClip]
/// / [MobileVideoNative.stabilizeClip]).
class PreRenderResult {
  const PreRenderResult({
    required this.path,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.audioCopied,
  });

  /// The derived MP4's path.
  final String path;

  /// The derived file's duration: the requested span's length.
  final int durationMs;

  /// The derived frame's dimensions (post-downscale).
  final int width;
  final int height;

  /// True when the output carries the span's audio (copied
  /// through sample-exact). False means the output is
  /// video-only: the source had no audio track, or its audio
  /// span could not be copied.
  final bool audioCopied;

  static PreRenderResult fromRaw(Object? raw, String passName) {
    if (raw is! Map) {
      throw StateError('Native $passName returned no result.');
    }
    final Map<Object?, Object?> result = raw;
    return PreRenderResult(
      path: result['path'] as String? ?? '',
      durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
      width: (result['width'] as num?)?.toInt() ?? 0,
      height: (result['height'] as num?)?.toInt() ?? 0,
      audioCopied: result['audioCopied'] as bool? ?? false,
    );
  }
}

/// The outcome of [MobileVideoNative.cutoutAlphaClip]: the
/// colour file ([path], audio included when [audioCopied])
/// and its frame-synced grayscale mask video ([maskPath]).
class AlphaCutoutResult {
  const AlphaCutoutResult({
    required this.path,
    required this.maskPath,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.audioCopied,
  });

  /// The colour MP4's path (the span's own colours).
  final String path;

  /// The mask MP4's path (grayscale, white = subject, same
  /// frame clock and dimensions as [path]).
  final String maskPath;

  /// The derived files' duration: the requested span's length.
  final int durationMs;
  final int width;
  final int height;

  /// True when the colour file carries the span's audio
  /// (copied through sample-exact), like the other cutout
  /// modes. The mask file is always video-only.
  final bool audioCopied;
}

/// The outcome of [MobileVideoNative.reverseClip].
class ReverseResult {
  const ReverseResult({
    required this.path,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.audioReversed,
  });

  /// The derived (reversed) MP4's path.
  final String path;

  /// The derived file's duration: the requested span's length.
  final int durationMs;

  /// The derived frame's dimensions (post-downscale, stored
  /// orientation — any source rotation is carried as the output's
  /// orientation hint, exactly as the source carried it).
  final int width;
  final int height;

  /// True when the output's audio is the source span's audio
  /// reversed. False means the output is video-only: either the
  /// source had no audio track, or its audio could not be
  /// reversed and the pass fell back to silence rather than
  /// failing the whole reverse.
  final bool audioReversed;
}

/// One overlay for [MobileVideoNative.compositeOverlays].
///
/// A 'video' overlay (the default) is the source range starting
/// at [sourceIn] lasting [duration], placed at [startOffset] on
/// the base's clock, drawn into the pixel rectangle ([x], [y],
/// [width], [height]) of the base frame ([x]/[y] are the
/// rectangle's TOP-LEFT corner, y down — the app's preview
/// coordinates, converted by the caller).
///
/// An 'image' overlay is a still image: [x]/[y] are its CENTRE
/// as frame fractions and [width] its width as a fraction of
/// the base width (height follows the image's aspect); it is
/// rotated [rotationDeg] degrees clockwise and drawn at
/// [opacity]. Both kinds evaluate the same extras per frame:
/// [animPreset]/[animDurationMs] (the Animation tool's shared
/// spec) and [trackPath] (a 2D point track's {tMs, dx, dy}
/// samples on the BASE clock — the centre shifts by the path
/// offset at the frame time). Video overlays may carry a chroma
/// key ([keyColorArgb] + [keyTolerance]).
///
/// A 'text' overlay (Curves & Time round, Phase A) renders
/// [text] natively as a bitmap: [x]/[y] are its CENTRE as frame
/// fractions, [textSize] is the font size as a fraction of the
/// base height, [colorArgb] the text colour, [bold] the face.
/// [sourcePath] is unused for text (pass ''). Keyframes ([kf])
/// apply to all three kinds: a list of {tMs, easing, v} maps,
/// tMs on the overlay's own window clock, v holding absolute
/// channel values ('x', 'y', 'scale', 'rot', 'opacity',
/// 'blend', 'mask'); driven channels replace the base fields
/// per frame.
class CompositeOverlay {
  const CompositeOverlay({
    required this.sourcePath,
    required this.startOffset,
    required this.duration,
    required this.sourceIn,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.kind = 'video',
    this.rotationDeg = 0,
    this.opacity = 1,
    this.keyColorArgb,
    this.keyTolerance = 50,
    this.animPreset = 'none',
    this.animDurationMs = 600,
    this.trackPath,
    this.kf,
    this.text,
    this.textSize = 0.07,
    this.colorArgb = 0xFFFFFFFF,
    this.bold = false,
    this.glowColorArgb,
    this.glowStrength = 0.6,
    this.captionBgArgb,
    this.fracGeom = false,
    this.blendMode = 'normal',
    this.blur = 0,
    this.maskKind,
    this.maskAngleDeg = 0,
    this.maskFeather = 0.15,
    this.maskPos = 0.5,
    this.maskInvert = false,
    this.paintPath,
    this.alphaMaskPath,
    this.outlineColorArgb,
    this.outlineWidth = 0.35,
    this.outlineOpacity = 1.0,
    this.outlineGlow = false,
    this.borderColorArgb,
    this.borderWidth = 0.3,
  });

  final String sourcePath;
  final Duration startOffset;
  final Duration duration;
  final Duration sourceIn;
  final double x;
  final double y;
  final double width;
  final double height;
  final String kind;
  final double rotationDeg;
  final double opacity;
  final int? keyColorArgb;
  final int keyTolerance;
  final String animPreset;
  final int animDurationMs;
  final List<Map<String, Object?>>? trackPath;

  /// Keyframes for this overlay (Phase A): {tMs, easing, v}
  /// maps on the overlay's own window clock. Null = none.
  final List<Map<String, Object?>>? kf;

  /// The text content for kind 'text' (null for other kinds).
  final String? text;

  /// Font size as a fraction of the base height ('text' kind).
  final double textSize;

  /// Text colour, ARGB ('text' kind).
  final int colorArgb;

  /// Bold face ('text' kind).
  final bool bold;

  /// Text glow (Batch-2 Phase E, 'text' kind): a soft blurred
  /// copy of the text in this colour (ARGB) baked UNDER the
  /// sharp text in the native text bitmap; null = no glow.
  /// [glowStrength] 0..1 scales the glow's spread and alpha.
  final int? glowColorArgb;
  final double glowStrength;

  /// Caption background pill (Manual Captions, 'text' kind):
  /// a translucent rounded box baked into the native text
  /// bitmap behind the glyphs, matching the stage preview's
  /// pill. Null = no pill (every plain text).
  final int? captionBgArgb;

  /// Fraction geometry (Phase C, video overlays): when true,
  /// [x]/[y] are the quad's CENTRE as frame fractions and
  /// [width] its width as a fraction of the base width (the
  /// height follows the source's display aspect) — the same
  /// convention as image overlays — instead of the legacy
  /// pixel rectangle. [rotationDeg] and [opacity] apply as
  /// usual.
  final bool fracGeom;

  /// Blend mode (Phase C): 'normal', 'overlay', 'darken',
  /// 'lighten', 'screen' or 'multiply'. The keyframe 'blend'
  /// channel is the mode's strength 0..1; without keyframes a
  /// non-normal mode applies at full strength.
  final String blendMode;

  /// Per-overlay blur 0..100 (Phase C): the overlay's texture
  /// is blurred before drawing (two-pass box blur in the
  /// composite shader, radius scaled by this value).
  final int blur;

  /// Mask (Phase C): [maskKind] null/'linear'/'mirror'/'rect'/
  /// 'oval'; [maskAngleDeg] rotates the linear/mirror edge;
  /// [maskFeather] 0..1 softens the edge; [maskPos] 0..1 is
  /// the edge position (the keyframe 'mask' channel drives
  /// it); [maskInvert] flips the kept side.
  final String? maskKind;
  final double maskAngleDeg;
  final double maskFeather;
  final double maskPos;
  final bool maskInvert;

  /// The brush-cutout mask PNG (Phase D): a white-on-black
  /// image sampled as the overlay's alpha mask (white = keep).
  /// Null = no painted mask.
  final String? paintPath;

  /// The transparent cutout's mask VIDEO (Batch-2): a
  /// grayscale MP4 (white = subject) rendered frame-synced
  /// with this overlay's colour source by the Finder alpha
  /// pass. The composite pass decodes it alongside the colour
  /// source and multiplies the overlay's alpha by the mask's
  /// luma per frame — real per-frame transparency. Null = no
  /// per-frame mask.
  final String? alphaMaskPath;

  /// The cutout outline (Batch-2 Phase B, video overlays
  /// carrying [alphaMaskPath] or [paintPath]): the composite
  /// pass derives a coloured band just outside the cut-out
  /// subject from the SAME mask texture. [outlineColorArgb]
  /// ARGB; null = no outline. [outlineWidth] 0..1 scales the
  /// band, [outlineOpacity] 0..1 its strength, [outlineGlow]
  /// blurs the band into a soft glow instead of a hard edge.
  final int? outlineColorArgb;
  final double outlineWidth;
  final double outlineOpacity;
  final bool outlineGlow;

  /// The image border (Batch-2 Phase B, kind 'image'): a
  /// coloured band at the image quad's edges, drawn in the
  /// same composite draw. [borderColorArgb] ARGB; null = no
  /// border. [borderWidth] 0..1 scales the band.
  final int? borderColorArgb;
  final double borderWidth;

  Map<String, Object?> toMap() => {
    'sourcePath': sourcePath,
    'startOffsetMs': startOffset.inMilliseconds,
    'durationMs': duration.inMilliseconds,
    'sourceInMs': sourceIn.inMilliseconds,
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    if (kind != 'video') 'kind': kind,
    if (rotationDeg != 0) 'rotationDeg': rotationDeg,
    if (opacity != 1) 'opacity': opacity,
    if (keyColorArgb != null) 'keyColorArgb': keyColorArgb,
    if (keyColorArgb != null && keyTolerance != 50)
      'keyTolerance': keyTolerance,
    if (animPreset != 'none') 'animPreset': animPreset,
    if (animPreset != 'none') 'animDurationMs': animDurationMs,
    if (trackPath != null) 'trackPath': trackPath,
    if (kf != null && kf!.isNotEmpty) 'kf': kf,
    if (kind == 'text') 'text': text ?? '',
    if (kind == 'text') 'textSize': textSize,
    if (kind == 'text') 'colorArgb': colorArgb,
    if (kind == 'text' && bold) 'bold': true,
    if (kind == 'text' && glowColorArgb != null)
      'glowColorArgb': glowColorArgb,
    if (kind == 'text' && glowColorArgb != null && glowStrength != 0.6)
      'glowStrength': glowStrength,
    if (kind == 'text' && captionBgArgb != null)
      'captionBgArgb': captionBgArgb,
    if (fracGeom) 'fracGeom': true,
    if (blendMode != 'normal') 'blendMode': blendMode,
    if (blur != 0) 'blur': blur,
    if (maskKind != null) 'maskKind': maskKind,
    if (maskKind != null && maskAngleDeg != 0)
      'maskAngleDeg': maskAngleDeg,
    if (maskKind != null && maskFeather != 0.15)
      'maskFeather': maskFeather,
    if (maskKind != null && maskPos != 0.5) 'maskPos': maskPos,
    if (maskKind != null && maskInvert) 'maskInvert': true,
    if (paintPath != null) 'paintPath': paintPath,
    if (alphaMaskPath != null) 'alphaMaskPath': alphaMaskPath,
    if (outlineColorArgb != null) 'outlineColorArgb': outlineColorArgb,
    if (outlineColorArgb != null && outlineWidth != 0.35)
      'outlineWidth': outlineWidth,
    if (outlineColorArgb != null && outlineOpacity != 1.0)
      'outlineOpacity': outlineOpacity,
    if (outlineColorArgb != null && outlineGlow) 'outlineGlow': true,
    if (borderColorArgb != null) 'borderColorArgb': borderColorArgb,
    if (borderColorArgb != null && borderWidth != 0.3)
      'borderWidth': borderWidth,
  };
}

/// The audio settings one `processAudio` render bakes, in the
/// engine's key form (see the app's AudioSettings): static
/// [volume] 0..2, edge fades in ms, the volume envelope as
/// {t, db} points, an optional beat pump map, the project
/// normalize flag, and the Voice Enhance preset flag. The native
/// pass applies them in order: Noise Reduce (when
/// [noiseStrength] > 0) + noise gate (when [noiseGateDb] set)
/// on the raw PCM -> voice chain (when [voiceEnhance])
/// -> EQ -> compressor -> reverb -> volume -> fades ->
/// envelope -> pump -> normalize. The EQ / compressor /
/// reverb stages (Batch-2 Phase E) are the Audio Editor FX
/// chain's own native sections (applyEq / applyCompressor /
/// applyReverb), called by this pass too.
class AudioProcessSpec {
  const AudioProcessSpec({
    this.volume = 1.0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.envelope = const <Map<String, Object?>>[],
    this.beatPump,
    this.gridBpm,
    this.gridOffsetMs = 0,
    this.normalize = false,
    this.voiceEnhance = false,
    this.noiseStrength = 0.0,
    this.noiseGateDb,
    this.muteRanges = const <Map<String, Object?>>[],
    this.eqLowDb = 0.0,
    this.eqMidDb = 0.0,
    this.eqHighDb = 0.0,
    this.compThresholdDb,
    this.compRatio = 3.0,
    this.reverbMix = 0.0,
  });

  final double volume;
  final int fadeInMs;
  final int fadeOutMs;
  final List<Map<String, Object?>> envelope;
  final Map<String, Object?>? beatPump;
  final double? gridBpm;
  final int gridOffsetMs;
  final bool normalize;
  final bool voiceEnhance;

  /// Spectral Noise Reduce strength 0..1 (0 = off). Classical
  /// spectral gating, auto-profiling the span's quietest 0.5 s.
  final double noiseStrength;

  /// Noise-gate threshold in dB; null = gate off.
  final double? noiseGateDb;

  /// A1 audio-segment mutes (video editor): ranges of the
  /// RENDER's own clock — {startMs, endMs} into the rendered
  /// span — that the native pass zeroes exactly. This is how a
  /// clip's muted A1 segments bake into its audio render
  /// without touching the picture. Empty = no segment mutes.
  final List<Map<String, Object?>> muteRanges;

  /// 3-band EQ gains in dB, −15..+15 (low shelf ~200 Hz,
  /// peaking ~1 kHz, high shelf ~4 kHz); 0 = flat.
  final double eqLowDb;
  final double eqMidDb;
  final double eqHighDb;

  /// Compressor threshold in dBFS; null = compressor off.
  /// [compRatio] is the ratio above the threshold (1..10).
  final double? compThresholdDb;
  final double compRatio;

  /// Room reverb wet mix 0..0.7; 0 = off.
  final double reverbMix;

  Map<String, Object?> toMap() {
    return <String, Object?>{
      'volume': volume,
      'fadeInMs': fadeInMs,
      'fadeOutMs': fadeOutMs,
      'envelope': envelope,
      if (beatPump != null) 'beatPump': beatPump,
      if (gridBpm != null) 'gridBpm': gridBpm,
      'gridOffsetMs': gridOffsetMs,
      'normalize': normalize,
      'voiceEnhance': voiceEnhance,
      if (noiseStrength > 0) 'noiseStrength': noiseStrength,
      if (noiseGateDb != null) 'noiseGateDb': noiseGateDb,
      if (muteRanges.isNotEmpty) 'muteRanges': muteRanges,
      if (eqLowDb != 0) 'eqLowDb': eqLowDb,
      if (eqMidDb != 0) 'eqMidDb': eqMidDb,
      if (eqHighDb != 0) 'eqHighDb': eqHighDb,
      if (compThresholdDb != null) 'compThresholdDb': compThresholdDb,
      if (compThresholdDb != null && compRatio != 3.0)
        'compRatio': compRatio,
      if (reverbMix > 0) 'reverbMix': reverbMix,
    };
  }

  /// A stable signature of the spec, mirroring the app model's
  /// signature so cache keys agree across the channel.
  String get signature {
    final StringBuffer b = StringBuffer()
      ..write('v=${volume.toStringAsFixed(3)};fi=$fadeInMs;fo=$fadeOutMs;env=');
    for (final Map<String, Object?> pt in envelope) {
      b.write('${pt['t']}:${(pt['db'] as num?)?.toStringAsFixed(2)},');
    }
    b.write(';pump=$beatPump;norm=$normalize;voice=$voiceEnhance');
    b.write(';nr=${noiseStrength.toStringAsFixed(2)};gate=$noiseGateDb');
    b.write(';eq=${eqLowDb.toStringAsFixed(1)},${eqMidDb.toStringAsFixed(1)},'
        '${eqHighDb.toStringAsFixed(1)};comp=$compThresholdDb,'
        '${compRatio.toStringAsFixed(1)};rev=${reverbMix.toStringAsFixed(2)}');
    if (muteRanges.isNotEmpty) {
      b.write(';mute=');
      for (final Map<String, Object?> r in muteRanges) {
        b.write('${r['startMs']}-${r['endMs']},');
      }
    }
    return b.toString();
  }
}

/// The result of a `processAudio` render: the derived file and
/// whether it carries video (V1 clip renders do; A-track entry
/// renders are audio-only M4A files).
class AudioRenderResult {
  const AudioRenderResult({
    required this.path,
    required this.durationMs,
    required this.hasVideo,
    required this.normalizeGainDb,
  });
  final String path;
  final int durationMs;
  final bool hasVideo;
  final double normalizeGainDb;
}

/// A fitted beat grid from `analyzeBeats`.
class BeatGridResult {
  const BeatGridResult({required this.bpm, required this.offsetMs});
  final double bpm;
  final int offsetMs;
}

/// The result of a `blendAudio` DJ blend render.
class BlendResult {
  const BlendResult({
    required this.path,
    required this.durationMs,
    required this.bpmA,
    required this.bpmB,
    required this.tempoMatched,
    required this.note,
  });
  final String path;
  final int durationMs;
  final double bpmA;
  final double bpmB;
  final bool tempoMatched;
  final String note;
}

/// Renders the span [startMs, endMs) of [sourcePath] with its
/// audio processed by [spec] into a derived file and returns its
/// description. When [keepVideo] is true the output is a full
/// MP4 (video carried through, re-encoded like the other
/// pre-renders); otherwise an audio-only M4A. The output lives
/// in the app cache (`audiorender/`), keyed by source + span +
/// spec signature, so re-applying the same settings is a cache
/// hit. Progress phase: 'audio'. iOS refuses with
/// `audio_process_not_supported`.
Future<AudioRenderResult> processAudioClip({
  required String sourcePath,
  required int startMs,
  required int endMs,
  required AudioProcessSpec spec,
  required bool keepVideo,
  required String operationId,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'processAudio',
    <String, Object?>{
      'sourcePath': sourcePath,
      'startMs': startMs,
      'endMs': endMs,
      'keepVideo': keepVideo,
      'operationId': operationId,
      'spec': spec.toMap(),
    },
  );
  if (raw is! Map) throw StateError('Native audio render returned no result.');
  final Map<Object?, Object?> result = raw;
  return AudioRenderResult(
    path: result['path'] as String? ?? '',
    durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
    hasVideo: result['hasVideo'] as bool? ?? false,
    normalizeGainDb: (result['normalizeGainDb'] as num?)?.toDouble() ?? 0.0,
  );
}

/// Fits a beat grid to [sourcePath]'s audio natively (energy-flux
/// onsets + grid fit mirroring audio_tools.analyze_beats).
/// Throws a PlatformException with code `no_beats_found` when
/// fewer than 4 usable onsets are found. iOS refuses with
/// `beat_analysis_not_supported`.
Future<BeatGridResult> analyzeBeatsNative({
  required String sourcePath,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'analyzeBeats',
    <String, Object?>{'sourcePath': sourcePath},
  );
  if (raw is! Map) throw StateError('Native beat analysis returned no result.');
  final Map<Object?, Object?> result = raw;
  return BeatGridResult(
    bpm: (result['bpm'] as num?)?.toDouble() ?? 0.0,
    offsetMs: (result['offsetMs'] as num?)?.toInt() ?? 0,
  );
}

/// One shot of a measured reference pattern.
class ReferenceShot {
  const ReferenceShot({
    required this.startMs,
    required this.endMs,
    required this.joinAfter,
    required this.joinDurationMs,
  });
  final int startMs;
  final int endMs;

  /// 'cut' or 'crossfade' — how this shot joins the next one;
  /// null on the last shot.
  final String? joinAfter;
  final int joinDurationMs;

  int get durationMs => endMs - startMs;
}

/// A reference video's measured editing pattern (Match This
/// Edit): the shot list with its joins, from `analyzeReference`.
class ReferencePattern {
  const ReferencePattern({
    required this.durationMs,
    required this.width,
    required this.height,
    required this.fps,
    required this.analysisFps,
    required this.hasAudio,
    required this.shots,
  });
  final int durationMs;
  final int width;
  final int height;
  final double fps;

  /// The sampling rate the measurement actually ran at (~5 fps;
  /// lower for very long references).
  final double analysisFps;
  final bool hasAudio;
  final List<ReferenceShot> shots;

  int get cuts =>
      shots.where((ReferenceShot s) => s.joinAfter == 'cut').length;
  int get crossfades =>
      shots.where((ReferenceShot s) => s.joinAfter == 'crossfade').length;

  int get medianShotMs {
    if (shots.isEmpty) return 0;
    final List<int> d = <int>[
      for (final ReferenceShot s in shots) s.durationMs,
    ]..sort();
    final int mid = d.length ~/ 2;
    return d.length.isOdd ? d[mid] : (d[mid - 1] + d[mid]) ~/ 2;
  }
}

/// Measures a reference video's editing pattern natively
/// (reference_mode.py's analyze_reference, ported): shot
/// boundaries, cut/crossfade joins and pacing, sampled at
/// ~5 fps. Throws a PlatformException with code
/// `reference_unreadable` when the file cannot be measured.
/// iOS refuses with `reference_analysis_not_supported`.
Future<ReferencePattern> analyzeReferenceNative({
  required String sourcePath,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'analyzeReference',
    <String, Object?>{'sourcePath': sourcePath},
  );
  if (raw is! Map) {
    throw StateError('Native reference analysis returned no result.');
  }
  final Map<Object?, Object?> result = raw;
  final List<ReferenceShot> shots = <ReferenceShot>[];
  final Object? rawShots = result['shots'];
  if (rawShots is List) {
    for (final Object? entry in rawShots) {
      if (entry is! Map) continue;
      final Map<Object?, Object?> shot = entry;
      shots.add(ReferenceShot(
        startMs: (shot['startMs'] as num?)?.toInt() ?? 0,
        endMs: (shot['endMs'] as num?)?.toInt() ?? 0,
        joinAfter: shot['joinAfter'] as String?,
        joinDurationMs: (shot['joinDurationMs'] as num?)?.toInt() ?? 0,
      ));
    }
  }
  return ReferencePattern(
    durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
    width: (result['width'] as num?)?.toInt() ?? 0,
    height: (result['height'] as num?)?.toInt() ?? 0,
    fps: (result['fps'] as num?)?.toDouble() ?? 0.0,
    analysisFps: (result['analysisFps'] as num?)?.toDouble() ?? 0.0,
    hasAudio: result['hasAudio'] as bool? ?? false,
    shots: shots,
  );
}

/// Renders a DJ blend of two audio sources into one audio-only
/// M4A: both are beat-analysed natively, B is phase-aligned to
/// A's grid at the handover, and an equal-power crossfade runs
/// over [beats] beats of A's tempo (blend_songs semantics).
/// HONEST LIMIT: no native tempo stretch is applied — when
/// [tempoMatch] is requested the result still reports
/// tempoMatched=false and its note states the grids drift after
/// the handover. Progress phase: 'blend'. iOS refuses with
/// `blend_not_supported`.
Future<BlendResult> blendAudioNative({
  required String sourceA,
  required String sourceB,
  required int beats,
  required bool tempoMatch,
  required double aVolume,
  required double bVolume,
  required String operationId,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'blendAudio',
    <String, Object?>{
      'sourceA': sourceA,
      'sourceB': sourceB,
      'beats': beats,
      'tempoMatch': tempoMatch,
      'aVolume': aVolume,
      'bVolume': bVolume,
      'operationId': operationId,
    },
  );
  if (raw is! Map) throw StateError('Native blend returned no result.');
  final Map<Object?, Object?> result = raw;
  return BlendResult(
    path: result['path'] as String? ?? '',
    durationMs: (result['durationMs'] as num?)?.toInt() ?? 0,
    bpmA: (result['bpmA'] as num?)?.toDouble() ?? 0.0,
    bpmB: (result['bpmB'] as num?)?.toDouble() ?? 0.0,
    tempoMatched: result['tempoMatched'] as bool? ?? false,
    note: result['note'] as String? ?? '',
  );
}
