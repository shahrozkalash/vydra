import 'export_profiles.dart';
import 'branding.dart';
import 'export_validation.dart';

/// One kept segment of the source for a segmented (multi-part)
/// export: the half-open range [start, end) as offsets into the
/// source. A segmented export renders each segment of the same input
/// and concatenates them into one output file, in list order.
class ExportSegment {
  const ExportSegment({required this.start, required this.end});

  final Duration start;
  final Duration end;

  Map<String, Object?> toMap() => {
    'startMs': start.inMilliseconds,
    'endMs': end.inMilliseconds,
  };
}

/// One clip of a multi-clip export: the half-open range
/// [start, end) of its OWN source file. A clips export renders one
/// clipped item per clip — each from its own source — and
/// concatenates them into the single output file, in list order.
/// This generalises [ExportSegment] (which is confined to ranges
/// of the one [ExportConfig.inputPath]) to timelines assembled
/// from several source files.
class ExportClip {
  const ExportClip({
    required this.sourcePath,
    required this.start,
    required this.end,
    this.speed = 1.0,
    this.muted = false,
    this.lutCube,
    this.lutSize,
  });

  final String sourcePath;
  final Duration start;
  final Duration end;

  /// Playback rate applied to this clip (1.0 = normal speed). The
  /// clip still renders the source range [start, end); in the
  /// output it occupies (end − start) / speed. Sent as `speed`
  /// only when it differs from 1.0. Android (Media3) applies it
  /// through the transformer's experimental speed-changing effect
  /// (a paired audio processor + video effect, so sound and
  /// picture stay in sync); the iOS build refuses clips entirely,
  /// speed included.
  final double speed;

  /// Per-part mute: this clip's item is built with its audio
  /// removed, while the rest of the composition keeps its sound.
  /// Composes with the config-wide `muteAudio` (either silences).
  /// Sent as `muted` only when true.
  final bool muted;

  /// This clip's OWN 3D colour LUT (Smart Continuity): when set,
  /// the native item builder grades THIS clip with this cube
  /// instead of the config-wide [ExportConfig.lutCube]. The app
  /// sends the COMPOSED cube (project grade, then the clip's
  /// correction), so the native side needs no composition logic.
  /// Same transport as the config LUT: [lutSize]³ packed ARGB
  /// ints in R-major order. Sent only when set.
  final List<int>? lutCube;

  /// The per-clip LUT cube's side length; required whenever
  /// [lutCube] is set.
  final int? lutSize;

  Map<String, Object?> toMap() => {
    'sourcePath': sourcePath,
    'startMs': start.inMilliseconds,
    'endMs': end.inMilliseconds,
    if (speed != 1.0) 'speed': speed,
    if (muted) 'muted': true,
    if (lutCube != null) ...{
      'lutCube': lutCube,
      'lutSize': lutSize,
    },
  };
}

/// One text overlay for the export: a string drawn over the
/// video while the OUTPUT (edit) clock is inside [start, end).
/// [x] / [y] place the text's centre as fractions of the frame
/// (0..1, y downward); [sizeScale] is a multiplier where 1.0
/// renders the text about 7% of the frame height tall;
/// [colorArgb] is an ARGB colour int. Android (Media3) renders
/// these with the effect pipeline's TextOverlay, splitting
/// timeline items at window boundaries so each text appears
/// exactly inside its window; the iOS build refuses them with a
/// typed `texts_not_supported` error.
class ExportText {
  const ExportText({
    required this.text,
    required this.start,
    required this.end,
    required this.x,
    required this.y,
    required this.sizeScale,
    required this.colorArgb,
    required this.bold,
    this.animPreset = 'none',
    this.animDurationMs = 600,
    this.trackPath,
  });

  final String text;
  final Duration start;
  final Duration end;
  final double x;
  final double y;
  final double sizeScale;
  final int colorArgb;
  final bool bold;

  /// The Animation tool's preset for this text (the shared
  /// animation spec). Media3 text overlays are static per
  /// timeline item, so the native side renders the animation
  /// STEPPED: the item splitter re-emits the text at bounded
  /// steps across the ramp with each step's evaluated
  /// anchor/scale/alpha.
  final String animPreset;
  final int animDurationMs;

  /// A 2D point track's path for a text attached to a tracked
  /// point, as {tMs, dx, dy} samples on the EDIT clock (the app
  /// converts the clip-clock path when it builds the export),
  /// already bounded to a small step count. The native splitter
  /// offsets the text's anchor by the path at each step.
  final List<Map<String, Object?>>? trackPath;

  Map<String, Object?> toMap() => {
    'text': text,
    'startMs': start.inMilliseconds,
    'endMs': end.inMilliseconds,
    'x': x,
    'y': y,
    'sizeScale': sizeScale,
    'colorArgb': colorArgb,
    'bold': bold,
    if (animPreset != 'none') 'animPreset': animPreset,
    if (animPreset != 'none') 'animDurationMs': animDurationMs,
    if (trackPath != null) 'trackPath': trackPath,
  };
}

/// One entry of an extra audio track for the export: the
/// source range [sourceIn, sourceIn + duration) placed at
/// [startOffset] on the edit (output) clock.
class ExportAudioClip {
  const ExportAudioClip({
    required this.sourcePath,
    required this.startOffset,
    required this.duration,
    required this.sourceIn,
  });

  final String sourcePath;
  final Duration startOffset;
  final Duration duration;
  final Duration sourceIn;

  Map<String, Object?> toMap() => {
    'sourcePath': sourcePath,
    'startOffsetMs': startOffset.inMilliseconds,
    'durationMs': duration.inMilliseconds,
    'sourceInMs': sourceIn.inMilliseconds,
  };
}

/// One extra audio track (A2, A3, …) for the export: its entries
/// in placement order. Android (Media3) renders each track as
/// one gap-led EditedMediaItemSequence in the same Composition
/// — silence before and between entries — and the Composition's
/// audio mixer sums the tracks with the main track's audio.
class ExportAudioTrack {
  const ExportAudioTrack({required this.clips});

  final List<ExportAudioClip> clips;

  Map<String, Object?> toMap() => {
    'clips': clips.map((c) => c.toMap()).toList(),
  };
}

enum VideoCodec { h264, hevc, proRes, vp9, av1, hevcWithAlpha }
enum AudioCodec { aac, pcm, opus }
enum DynamicRange { sdr, hdr10, hlg }
enum PixelDepth { eightBit, tenBit }

class ExportConfig {
  const ExportConfig({
    required this.inputPath,
    required this.outputPath,
    required this.profile,
    this.videoCodec = VideoCodec.h264,
    this.audioCodec = AudioCodec.aac,
    this.dynamicRange = DynamicRange.sdr,
    this.pixelDepth = PixelDepth.eightBit,
    this.preserveAlpha = false,
    this.customFrameRate,
    this.customVideoBitrate,
    this.includeAudio = true,
    this.watermark,
    this.metadata = const {},
    this.trimStart,
    this.trimEnd,
    this.segments,
    this.muteAudio = false,
    this.clips,
    this.texts,
    this.targetWidth,
    this.targetHeight,
    this.audioTracks,
    this.lutCube,
    this.lutSize,
  });

  final String inputPath;
  final String outputPath;
  final ExportProfile profile;
  final VideoCodec videoCodec;
  final AudioCodec audioCodec;
  final DynamicRange dynamicRange;
  final PixelDepth pixelDepth;
  final bool preserveAlpha;
  final int? customFrameRate;
  final int? customVideoBitrate;
  final bool includeAudio;
  final WatermarkConfig? watermark;
  final Map<String, String> metadata;

  /// Trim range, as offsets into the source. Either bound may be null
  /// (open-ended); both null means the whole source is exported. When a
  /// bound is set it is sent to the native side as `trimStartMs` /
  /// `trimEndMs` and applied as a clipping configuration on the input.
  /// Android (Media3) honours it; the iOS build refuses trimmed exports
  /// with a typed `trim_not_supported` error rather than exporting the
  /// untrimmed file.
  final Duration? trimStart;
  final Duration? trimEnd;

  /// Kept segments of the source for a multi-part export, in order.
  /// When set (and non-empty), the native side renders one clipped
  /// item per segment from the same input and concatenates them into
  /// the single output file; anything between segments is left out.
  /// Mutually exclusive with [trimStart]/[trimEnd] — a one-segment
  /// export is just a trim and should use those instead. Android
  /// (Media3) honours it; the iOS build refuses segmented exports
  /// with a typed `segments_not_supported` error.
  final List<ExportSegment>? segments;

  /// When true, the output carries no audio track at all. Sent to
  /// the native side as `muteAudio` only when true. Android (Media3)
  /// applies it on both the single-item and the segmented path via
  /// `EditedMediaItem.setRemoveAudio`; iOS simply skips building its
  /// audio pipeline. Independent of [includeAudio] — either one
  /// being off silences the export.
  final bool muteAudio;

  /// The multi-clip timeline for the export: one [ExportClip] per
  /// timeline clip, each a range of its own source file. When set
  /// (and non-empty), the native side renders one clipped item per
  /// clip and concatenates them into the single output file.
  /// Mutually exclusive with [trimStart]/[trimEnd] and [segments] —
  /// those describe ranges of the one [inputPath], while clips
  /// carry their sources with them. [inputPath] is still required
  /// (validation and older pipelines read it); callers set it to
  /// the first clip's source. Android (Media3) honours clips; the
  /// iOS build refuses them with a typed `clips_not_supported`
  /// error, the same posture it takes for [segments].
  final List<ExportClip>? clips;

  /// Text overlays to burn into the rendered file, timed on the
  /// output (edit) clock. Composes with every timeline shape
  /// (trim, segments, clips): the native side splits items at
  /// the windows' boundaries so each text is present exactly
  /// inside its window. Null or empty means no overlays.
  final List<ExportText>? texts;

  /// An explicit output frame size, overriding the profile's
  /// dimensions for the rendered picture (the platform export
  /// presets: 1080×1920, 1920×1080, 1080×1080). Both null (the
  /// default) keeps the profile/source frame. When set, Android
  /// (Media3) presents every item into exactly this frame with
  /// CROP-TO-FILL semantics (Presentation
  /// LAYOUT_SCALE_TO_FIT_WITH_CROP): a mismatched aspect fills
  /// the frame, cropping the overflow — what Reels/TikTok
  /// uploads expect. The iOS build refuses target sizes with a
  /// typed `preset_not_supported` error rather than silently
  /// exporting the source frame. Sent as `targetWidth` /
  /// `targetHeight` only when both are set.
  final int? targetWidth;
  final int? targetHeight;

  /// The extra audio tracks (A2, A3, …) to mix into the export
  /// alongside the main timeline's audio. Null or empty means
  /// none. Android (Media3) honours them (one gap-led sequence
  /// per track in the Composition; the mixer sums them); the
  /// iOS build refuses them with a typed
  /// `audio_tracks_not_supported` error. Project mute does NOT
  /// silence these tracks — exactly as in the preview, mute
  /// silences the main track's audio only.
  final List<ExportAudioTrack>? audioTracks;

  /// A 3D colour LUT applied to the whole video in the render:
  /// [lutCube] holds [lutSize]³ packed ARGB ints in R-major
  /// order (index = (r × size + g) × size + b, each entry the
  /// OUTPUT colour for that lattice input colour, alpha ignored
  /// and written as 0xFF). Null (the default) means no grade.
  /// Android (Media3) applies it through the effect pipeline's
  /// SingleColorLut, ahead of text overlays, on every timeline
  /// shape; the iOS build refuses it with a typed
  /// `grade_not_supported` error. Sent as `lutCube` / `lutSize`
  /// only when set.
  final List<int>? lutCube;

  /// The LUT cube's side length (17 for the app's grades).
  /// Required — and validated — whenever [lutCube] is set.
  final int? lutSize;

  int get frameRate => customFrameRate ?? profile.frameRate;
  int get videoBitrate => customVideoBitrate ?? profile.videoBitrate;

  List<ExportIssue> validate() => validateExportConfig(this);

  Map<String, Object?> toMap() => {
    'inputPath': inputPath,
    'outputPath': outputPath,
    'profile': {
      'id': profile.id, 'width': profile.width, 'height': profile.height,
      'frameRate': frameRate, 'videoBitrate': videoBitrate,
    },
    'videoCodec': videoCodec.name,
    'audioCodec': audioCodec.name,
    'dynamicRange': dynamicRange.name,
    'pixelDepth': pixelDepth.name,
    'preserveAlpha': preserveAlpha,
    'includeAudio': includeAudio,
    'watermark': watermark?.toMap(),
    'metadata': metadata,
    if (trimStart != null) 'trimStartMs': trimStart!.inMilliseconds,
    if (trimEnd != null) 'trimEndMs': trimEnd!.inMilliseconds,
    if (segments != null)
      'segments': segments!.map((s) => s.toMap()).toList(),
    if (muteAudio) 'muteAudio': true,
    if (clips != null) 'clips': clips!.map((c) => c.toMap()).toList(),
    if (texts != null) 'texts': texts!.map((t) => t.toMap()).toList(),
    if (targetWidth != null && targetHeight != null) ...{
      'targetWidth': targetWidth,
      'targetHeight': targetHeight,
    },
    if (audioTracks != null)
      'audioTracks': audioTracks!.map((t) => t.toMap()).toList(),
    if (lutCube != null) ...{
      'lutCube': lutCube,
      'lutSize': lutSize,
    },
  };
}
