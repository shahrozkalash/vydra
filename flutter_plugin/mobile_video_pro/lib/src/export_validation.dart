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
  final List<ExportSegment>? segments = c.segments;
  if (segments != null) {
    if (segments.isEmpty) {
      error('invalid_segments', 'Segments must not be empty when provided.');
    }
    if (c.trimStart != null || c.trimEnd != null) {
      error(
        'invalid_segments',
        'Provide either a trim range or segments, not both.',
      );
    }
    // Structural checks only: ExportConfig carries no source duration,
    // so the "within duration" bound is enforced by the caller (the
    // app knows the duration) and re-checked natively where cheap.
    Duration? previousEnd;
    for (final ExportSegment segment in segments) {
      if (segment.start < Duration.zero) {
        error('invalid_segments', 'Segment start must not be negative.');
      }
      if (segment.end <= segment.start) {
        error(
          'invalid_segments',
          'Segment end must be after segment start.',
        );
      }
      if (previousEnd != null && segment.start < previousEnd) {
        error(
          'invalid_segments',
          'Segments must be ordered and must not overlap.',
        );
      }
      previousEnd = segment.end;
    }
  }
  final List<ExportClip>? clips = c.clips;
  if (clips != null) {
    if (clips.isEmpty) {
      error('invalid_clips', 'Clips must not be empty when provided.');
    }
    if (c.trimStart != null || c.trimEnd != null || segments != null) {
      error(
        'invalid_clips',
        'Provide either a trim range, segments, or clips, not a mix.',
      );
    }
    // Structural checks only, as with segments: ranges are checked
    // against each source's real duration by the caller and the
    // native side. Clips need NOT be ordered against each other —
    // each range lives in its own source file.
    for (final ExportClip clip in clips) {
      if (clip.sourcePath.trim().isEmpty) {
        error('invalid_clips', 'Every clip needs a source path.');
      }
      if (clip.start < Duration.zero) {
        error('invalid_clips', 'Clip start must not be negative.');
      }
      if (clip.end <= clip.start) {
        error('invalid_clips', 'Clip end must be after clip start.');
      }
      if (clip.speed.isNaN || clip.speed <= 0 || clip.speed > 8) {
        error(
          'invalid_clips',
          'Clip speed must be a positive rate no greater than 8x.',
        );
      }
      // Per-clip LUT (Smart Continuity): same cube contract as
      // the config-wide LUT.
      if (clip.lutCube != null) {
        if (clip.lutSize == null || clip.lutSize! < 2) {
          error(
            'invalid_grade',
            'A per-clip colour LUT needs its cube size (at least 2).',
          );
        } else if (clip.lutCube!.length !=
            clip.lutSize! * clip.lutSize! * clip.lutSize!) {
          error(
            'invalid_grade',
            'A per-clip colour LUT cube must hold exactly size³ entries.',
          );
        }
      } else if (clip.lutSize != null) {
        error(
          'invalid_grade',
          'A per-clip LUT size without a LUT cube is meaningless.',
        );
      }
    }
  }
  final List<ExportText>? texts = c.texts;
  if (texts != null) {
    for (final ExportText text in texts) {
      if (text.text.isEmpty) {
        error('invalid_texts', 'Text overlays must not be empty strings.');
      }
      if (text.start < Duration.zero || text.end <= text.start) {
        error(
          'invalid_texts',
          'A text overlay window must start at or after zero and end after it starts.',
        );
      }
      if (text.x.isNaN || text.y.isNaN ||
          text.x < 0 || text.x > 1 || text.y < 0 || text.y > 1) {
        error(
          'invalid_texts',
          'Text overlay positions must be fractions between 0 and 1.',
        );
      }
      if (text.sizeScale.isNaN || text.sizeScale <= 0) {
        error('invalid_texts', 'Text overlay size must be positive.');
      }
    }
  }
  if ((c.targetWidth == null) != (c.targetHeight == null)) {
    error(
      'invalid_dimensions',
      'Target width and height must be provided together.',
    );
  }
  if (c.targetWidth != null && c.targetHeight != null) {
    if (c.targetWidth! <= 0 || c.targetHeight! <= 0 ||
        c.targetWidth!.isOdd || c.targetHeight!.isOdd) {
      error(
        'invalid_dimensions',
        'Target dimensions must be positive even numbers for broad codec compatibility.',
      );
    }
  }
  final List<int>? lutCube = c.lutCube;
  if (lutCube != null) {
    final int? lutSize = c.lutSize;
    if (lutSize == null || lutSize < 2) {
      error(
        'invalid_grade',
        'A colour LUT needs its cube size (at least 2).',
      );
    } else if (lutCube.length != lutSize * lutSize * lutSize) {
      error(
        'invalid_grade',
        'The colour LUT cube must hold exactly size³ entries.',
      );
    }
  } else if (c.lutSize != null) {
    error(
      'invalid_grade',
      'A LUT size without a LUT cube is meaningless.',
    );
  }
  final List<ExportAudioTrack>? audioTracks = c.audioTracks;
  if (audioTracks != null) {
    for (final ExportAudioTrack track in audioTracks) {
      for (final ExportAudioClip clip in track.clips) {
        if (clip.sourcePath.trim().isEmpty) {
          error(
            'invalid_audio_tracks',
            'Every audio-track entry needs a source path.',
          );
        }
        if (clip.startOffset < Duration.zero || clip.sourceIn < Duration.zero) {
          error(
            'invalid_audio_tracks',
            'Audio-track offsets must not be negative.',
          );
        }
        if (clip.duration <= Duration.zero) {
          error(
            'invalid_audio_tracks',
            'Audio-track entries must have a positive duration.',
          );
        }
      }
    }
  }
  return out;
}
