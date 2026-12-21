import 'dart:typed_data';

import 'web_media_types.dart';

export 'web_media_types.dart';

/// Android/iOS/desktop: browser media APIs do not exist and the
/// native paths remain in charge.
bool get webMediaSupported => false;

Future<List<WebPickedFile>> pickWebFiles({
  required String accept,
  bool multiple = false,
}) async =>
    const <WebPickedFile>[];

Future<bool> downloadWebBytes(
  Uint8List bytes,
  String filename,
  String mimeType,
) async =>
    false;

Future<Uint8List?> encodeWebImage(
  Uint8List pngBytes,
  String format,
  int quality,
) async =>
    null;

Future<WebExportResult?> exportWebVideo({
  required List<WebVideoSegment> segments,
  required List<WebAudioSegment> audio,
  required List<WebTextOverlay> texts,
  required int width,
  required int height,
}) async =>
    null;

Future<Uint8List?> renderWebAudioMixWav({
  required List<WebAudioSegment> clips,
  required int totalMs,
}) async =>
    null;

Future<List<double>?> webAudioPeaks({
  required Uint8List bytes,
  required int buckets,
  required int startMs,
  required int endMs,
}) async =>
    null;

Future<Uint8List?> captureWebVideoFrame({
  required Uint8List bytes,
  required int atMs,
}) async =>
    null;
