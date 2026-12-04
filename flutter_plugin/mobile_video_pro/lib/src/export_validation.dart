import 'export_config.dart';

enum IssueSeverity { warning, error }

class ExportIssue {
  const ExportIssue(this.code, this.message, this.severity);
  final String code;
  final String message;
  final IssueSeverity severity;
  @override
  String toString() => '$code: $message';
}

class ExportValidationException implements Exception {
  ExportValidationException(this.issues);
  final List<ExportIssue> issues;
  @override
  String toString() => 'ExportValidationException: ${issues.join('; ')}';
}

List<ExportIssue> validateExportConfig(ExportConfig c) {
  final out = <ExportIssue>[];
  void error(String code, String message) =>
      out.add(ExportIssue(code, message, IssueSeverity.error));
  void warning(String code, String message) =>
      out.add(ExportIssue(code, message, IssueSeverity.warning));

  if (c.inputPath.trim().isEmpty) error('missing_input', 'Input path is required.');
  if (c.outputPath.trim().isEmpty) error('missing_output', 'Output path is required.');
  if (c.inputPath.isNotEmpty && c.inputPath == c.outputPath) {
    error('same_path', 'Input and output paths must differ.');
  }
  if (c.profile.width <= 0 || c.profile.height <= 0 ||
      c.profile.width.isOdd || c.profile.height.isOdd) {
    error('invalid_dimensions', 'Dimensions must be positive even numbers for broad codec compatibility.');
  }
  if (c.frameRate < 1 || c.frameRate > 120) {
    error('invalid_fps', 'Frame rate must be between 1 and 120 FPS.');
  }
  if (c.videoBitrate < 100000 || c.videoBitrate > 200000000) {
    error('invalid_bitrate', 'Video bitrate must be between 100 kbps and 200 Mbps.');
  }
  if (c.pixelDepth == PixelDepth.tenBit && c.dynamicRange == DynamicRange.sdr) {
    warning('10bit_sdr', '10-bit SDR is valid in some workflows, but color metadata must be set deliberately.');
  }
  if (c.dynamicRange != DynamicRange.sdr && c.pixelDepth != PixelDepth.tenBit) {
    error('hdr_requires_10bit', 'HDR export requires a 10-bit pipeline in this toolkit.');
  }
  if (c.preserveAlpha && c.videoCodec != VideoCodec.hevcWithAlpha &&
      c.videoCodec != VideoCodec.proRes) {
    error('alpha_codec', 'Selected codec is not configured for alpha preservation.');
  }
  if (c.preserveAlpha && c.dynamicRange != DynamicRange.sdr) {
    warning('alpha_hdr', 'HDR plus alpha support is highly format- and platform-dependent.');
  }
  if (c.videoCodec == VideoCodec.proRes && c.profile.width > 3840) {
    warning('large_prores', 'High-resolution ProRes may exceed mobile memory or storage limits.');
  }
  if (!c.includeAudio && c.audioCodec != AudioCodec.aac) {
    warning('unused_audio_codec', 'Audio codec is ignored because audio is disabled.');
  }
  if (c.trimStart != null && c.trimStart! < Duration.zero) {
    error('invalid_trim', 'Trim start must not be negative.');
  }
  if (c.trimEnd != null && c.trimEnd! <= Duration.zero) {
    error('invalid_trim', 'Trim end must be after the start of the source.');
  }
  if (c.trimStart != null && c.trimEnd != null && c.trimEnd! <= c.trimStart!) {
    error('invalid_trim', 'Trim end must be after trim start.');
  }
  return out;
}
