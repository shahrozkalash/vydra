import 'dart:typed_data';

/// Shared types for the browser media bridge. Android uses the
/// stub implementation; Flutter web uses the real browser APIs.
class WebPickedFile {
  const WebPickedFile({
    required this.name,
    required this.bytes,
    required this.mimeType,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;
}

class WebExportResult {
  const WebExportResult({
    required this.bytes,
    required this.mimeType,
    required this.extension,
    this.silentFallback = false,
  });

  final Uint8List bytes;
  final String mimeType;
  final String extension;
  final bool silentFallback;
}

class WebVideoSegment {
  const WebVideoSegment({
    required this.bytes,
    required this.startMs,
    required this.endMs,
    this.speed = 1.0,
    this.muted = false,
    this.volume = 1.0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
  });

  final Uint8List bytes;
  final int startMs;
  final int endMs;
  final double speed;
  final bool muted;
  final double volume;
  final int fadeInMs;
  final int fadeOutMs;

  int get timelineDurationMs =>
      ((endMs - startMs) / (speed <= 0 ? 1.0 : speed)).round();
}

class WebAudioSegment {
  const WebAudioSegment({
    required this.bytes,
    required this.timelineStartMs,
    required this.sourceStartMs,
    required this.durationMs,
    this.volume = 1.0,
    this.pan = 0.0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
  });

  final Uint8List bytes;
  final int timelineStartMs;
  final int sourceStartMs;
  final int durationMs;
  final double volume;
  final double pan;
  final int fadeInMs;
  final int fadeOutMs;
}

class WebTextOverlay {
  const WebTextOverlay({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  final String text;
  final int startMs;
  final int endMs;
}
