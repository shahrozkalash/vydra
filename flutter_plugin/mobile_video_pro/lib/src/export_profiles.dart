import 'export_config.dart';

class ExportProfile {
  const ExportProfile({
    required this.id,
    required this.label,
    required this.width,
    required this.height,
    required this.frameRate,
    required this.videoBitrate,
    this.description = '',
  });

  final String id;
  final String label;
  final int width;
  final int height;
  final int frameRate;
  final int videoBitrate;
  final String description;

  double get aspectRatio => width / height;

  ExportConfig configure({
    required String inputPath,
    required String outputPath,
    VideoCodec videoCodec = VideoCodec.h264,
    AudioCodec audioCodec = AudioCodec.aac,
    Duration? trimStart,
    Duration? trimEnd,
    List<ExportSegment>? segments,
  }) => ExportConfig(
    inputPath: inputPath,
    outputPath: outputPath,
    profile: this,
    videoCodec: videoCodec,
    audioCodec: audioCodec,
    trimStart: trimStart,
    trimEnd: trimEnd,
    segments: segments,
  );
}

class ExportProfiles {
  ExportProfiles._();

  static const vertical1080 = ExportProfile(
    id: 'vertical_1080', label: 'Vertical 1080p', width: 1080, height: 1920,
    frameRate: 30, videoBitrate: 12000000,
  );
  static const square1080 = ExportProfile(
    id: 'square_1080', label: 'Square 1080p', width: 1080, height: 1080,
    frameRate: 30, videoBitrate: 10000000,
  );
  static const landscape1080 = ExportProfile(
    id: 'landscape_1080', label: 'Landscape 1080p', width: 1920, height: 1080,
    frameRate: 30, videoBitrate: 16000000,
  );
  static const tiktok = ExportProfile(
    id: 'tiktok_1080', label: 'TikTok 1080p', width: 1080, height: 1920,
    frameRate: 30, videoBitrate: 12000000,
  );
  static const instagramReels = ExportProfile(
    id: 'instagram_reels_1080', label: 'Instagram Reels 1080p', width: 1080, height: 1920,
    frameRate: 30, videoBitrate: 12000000,
  );
  static const youtubeShorts = ExportProfile(
    id: 'youtube_shorts_1080', label: 'YouTube Shorts 1080p', width: 1080, height: 1920,
    frameRate: 30, videoBitrate: 16000000,
  );
  static const youtube1080 = ExportProfile(
    id: 'youtube_1080', label: 'YouTube 1080p', width: 1920, height: 1080,
    frameRate: 30, videoBitrate: 16000000,
  );

  static const all = <ExportProfile>[
    vertical1080, square1080, landscape1080, tiktok, instagramReels,
    youtubeShorts, youtube1080,
  ];
}
