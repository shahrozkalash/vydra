import 'package:flutter/services.dart';

/// One frame's Best Thumbnail score (M4): the combined
/// heuristic [score] (0..1, comparable within one request), the
/// raw Laplacian-variance [sharpness], the [exposure] term
/// (0..1), and the candidate JPEG's [path] (null when the frame
/// could not be written).
class FrameScore {
  const FrameScore({
    required this.tMs,
    required this.path,
    required this.score,
    required this.sharpness,
    required this.exposure,
  });
  final int tMs;
  final String? path;
  final double score;
  final double sharpness;
  final double exposure;
}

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

  /// Scores one frame per entry of [timestampsMs] for Best
  /// Thumbnail (sharpness + exposure + a light composition
  /// heuristic, natively) and writes each candidate as a JPEG in
  /// the cache. Returns one [FrameScore] per GRABBED frame —
  /// frames that could not be grabbed are omitted. Throws a
  /// [PlatformException] with code `input_missing` when the
  /// source does not exist. iOS refuses with
  /// `thumbnail_scoring_not_supported`.
  static Future<List<FrameScore>> scoreFrames(
    String sourcePath,
    List<int> timestampsMs,
  ) async {
    if (timestampsMs.isEmpty) return const <FrameScore>[];
    final Object? raw = await _methods.invokeMethod<Object?>(
      'scoreFrames',
      <String, Object?>{
        'sourcePath': sourcePath,
        'timestampsMs': timestampsMs,
      },
    );
    if (raw is! List) return const <FrameScore>[];
    final List<FrameScore> out = <FrameScore>[];
    for (final Object? entry in raw) {
      if (entry is! Map) continue;
      final Map<Object?, Object?> m = entry;
      out.add(FrameScore(
        tMs: (m['tMs'] as num?)?.toInt() ?? 0,
        path: m['path'] as String?,
        score: (m['score'] as num?)?.toDouble() ?? 0.0,
        sharpness: (m['sharpness'] as num?)?.toDouble() ?? 0.0,
        exposure: (m['exposure'] as num?)?.toDouble() ?? 0.0,
      ));
    }
    return out;
  }
}
