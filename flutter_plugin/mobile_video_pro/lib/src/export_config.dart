import 'export_profiles.dart';
import 'branding.dart';
import 'export_validation.dart';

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
  };
}
