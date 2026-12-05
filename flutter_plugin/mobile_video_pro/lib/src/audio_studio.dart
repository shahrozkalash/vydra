import 'native_media.dart';

/// Audio Studio (Phase 7) native routes: waveform peaks and
/// the multi-track mixdown. Both are windowed natively, so
/// long projects stay memory-flat.

/// Computes [buckets] waveform peaks (max-abs mono, 0..1) for
/// the span [startMs, endMs) of the file at [sourcePath].
Future<List<double>> computePeaksNative({
  required String sourcePath,
  required int startMs,
  required int endMs,
  required int buckets,
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'computePeaks',
    <String, Object?>{
      'sourcePath': sourcePath,
      'startMs': startMs,
      'endMs': endMs,
      'buckets': buckets,
    },
  );
  if (raw is! Map) {
    throw StateError('computePeaks returned no result.');
  }
  final Object? rawPeaks = raw['peaks'];
  if (rawPeaks is! List) return const <double>[];
  return rawPeaks
      .whereType<num>()
      .map((num n) => n.toDouble())
      .toList();
}

/// One clip in a mixdown track spec (channel map form).
Map<String, Object?> mixClipSpec({
  required String path,
  required int startMs,
  required int sourceStartMs,
  required int sourceEndMs,
  double volume = 1.0,
  int fadeInMs = 0,
  int fadeOutMs = 0,
}) {
  return <String, Object?>{
    'path': path,
    'startMs': startMs,
    'sourceStartMs': sourceStartMs,
    'sourceEndMs': sourceEndMs,
    'volume': volume,
    'fadeInMs': fadeInMs,
    'fadeOutMs': fadeOutMs,
  };
}

/// One track in a mixdown spec (channel map form).
Map<String, Object?> mixTrackSpec({
  double volume = 1.0,
  double pan = 0.0,
  required List<Map<String, Object?>> clips,
}) {
  return <String, Object?>{
    'volume': volume,
    'pan': pan,
    'clips': clips,
  };
}

/// Mixes [tracks] (already solo/mute-resolved by the caller)
/// into one file at [outputPath] — 'wav' (PCM16) or 'm4a'
/// (AAC), 48 kHz stereo — and returns the path. Progress
/// arrives on the export progress channel under
/// [operationId] with phase 'mix'.
Future<String> mixAudioNative({
  required List<Map<String, Object?>> tracks,
  required int totalMs,
  required String outputPath,
  String format = 'm4a',
  String operationId = '',
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'mixAudio',
    <String, Object?>{
      'tracks': tracks,
      'totalMs': totalMs,
      'outputPath': outputPath,
      'format': format,
      'operationId': operationId,
    },
  );
  if (raw is! Map) {
    throw StateError('mixAudio returned no result.');
  }
  final Object? path = raw['path'];
  if (path is! String || path.isEmpty) {
    throw StateError('mixAudio returned no path.');
  }
  return path;
}

/// Renders one clip span [startMs, endMs) of [sourcePath]
/// through an effect chain ([fx] is AudioFx.toNativeMap's
/// shape) into [outputPath] (an M4A at 48 kHz) and returns
/// the rendered duration in ms. Spans over 6 minutes
/// (4 with Noise Reduce on) are refused natively with
/// `fx_span_too_long`.
Future<int> renderAudioFxNative({
  required String sourcePath,
  required int startMs,
  required int endMs,
  required Map<String, Object?> fx,
  required String outputPath,
  String operationId = '',
}) async {
  final Object? raw = await MobileVideoNative.invokeRaw(
    'renderAudioFx',
    <String, Object?>{
      'sourcePath': sourcePath,
      'startMs': startMs,
      'endMs': endMs,
      'fx': fx,
      'outputPath': outputPath,
      'operationId': operationId,
    },
  );
  if (raw is! Map) {
    throw StateError('renderAudioFx returned no result.');
  }
  return (raw['durationMs'] as num?)?.toInt() ?? 0;
}
