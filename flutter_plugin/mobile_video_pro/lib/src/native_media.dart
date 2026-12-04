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
      },
    );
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

/// One overlay video for [MobileVideoNative.compositeOverlays]:
/// the source range starting at [sourceIn] lasting [duration],
/// placed at [startOffset] on the base's clock, drawn into the
/// pixel rectangle ([x], [y], [width], [height]) of the base
/// frame ([x]/[y] are the rectangle's TOP-LEFT corner, y down —
/// the app's preview coordinates, converted by the caller).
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
  });

  final String sourcePath;
  final Duration startOffset;
  final Duration duration;
  final Duration sourceIn;
  final double x;
  final double y;
  final double width;
  final double height;

  Map<String, Object?> toMap() => {
    'sourcePath': sourcePath,
    'startOffsetMs': startOffset.inMilliseconds,
    'durationMs': duration.inMilliseconds,
    'sourceInMs': sourceIn.inMilliseconds,
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };
}
