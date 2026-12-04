import 'package:flutter/services.dart';

/// Still-frame extraction for timeline filmstrips.
///
/// The native side (MediaMetadataRetriever on Android,
/// AVAssetImageGenerator on iOS) grabs one frame per requested
/// timestamp, scales it to [heightPx] tall keeping the source's
/// aspect ratio, and writes it as a JPEG in the app's cache
/// directory. File names are keyed by the source plus the
/// timestamp, so asking for the same frame again returns the
/// cached file without re-extracting.
///
/// Frames travel as file paths, never as bytes: a filmstrip asks
/// for many stills at once and paths keep the channel payload
/// tiny. A null entry means that one frame could not be grabbed
/// (a timestamp past the end, an unreadable GOP, …) — the rest of
/// the batch still succeeds.
class MobileVideoFrames {
  static const _methods = MethodChannel('mobile_video_pro/export');

  /// Extracts one JPEG per entry of [timestampsMs] (millisecond
  /// offsets into the source at [sourcePath]) and returns their
  /// file paths in request order, with nulls where a frame could
  /// not be grabbed. The whole batch is ONE platform call.
  ///
  /// Throws a [PlatformException] with code `input_missing` when
  /// the source file does not exist, and `invalid_arguments` when
  /// the arguments are malformed.
  static Future<List<String?>> extractFrames(
    String sourcePath,
    List<int> timestampsMs, {
    int heightPx = 96,
  }) async {
    if (timestampsMs.isEmpty) return const <String?>[];
    final Object? raw = await _methods.invokeMethod<Object?>(
      'extractFrames',
      <String, Object?>{
        'sourcePath': sourcePath,
        'timestampsMs': timestampsMs,
        'heightPx': heightPx,
      },
    );
    if (raw is! List) return List<String?>.filled(timestampsMs.length, null);
    return raw
        .map((Object? e) => e as String?)
        .toList(growable: false);
  }
}
