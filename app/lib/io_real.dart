/// Real dart:io (Android/iOS/desktop) plus the two helpers whose
/// framework constructors require a real dart:io [File]. Behaviour on
/// Android is identical to calling Image.file /
/// VideoPlayerController.file directly.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

export 'dart:io';

Widget fileImage(
  File file, {
  double? width,
  double? height,
  BoxFit? fit,
  bool gaplessPlayback = false,
  ImageErrorWidgetBuilder? errorBuilder,
  int? cacheWidth,
  int? cacheHeight,
  FilterQuality filterQuality = FilterQuality.high,
}) {
  // PERF (2026-12-18): decode at display size, not source
  // size. Without cacheWidth a 124x70 project thumbnail of a
  // 12 MP photo decoded the full 4000x3000 bitmap (~48 MB
  // RGBA) to show 124x70 logical px; capped at 2x display
  // size it decodes ~248x140 (~0.14 MB). Callers with no
  // explicit size (previews) keep full decode; explicit
  // cacheWidth/cacheHeight always win.
  final int? decodeW = cacheWidth ??
      (width != null && width.isFinite && width > 0
          ? (width * 2).round()
          : null);
  final int? decodeH = cacheHeight ??
      (height != null && height.isFinite && height > 0
          ? (height * 2).round()
          : null);
  return Image.file(
    file,
    width: width,
    height: height,
    fit: fit,
    gaplessPlayback: gaplessPlayback,
    filterQuality: filterQuality,
    errorBuilder: errorBuilder,
    cacheWidth: decodeW,
    cacheHeight: decodeH,
  );
}

VideoPlayerController fileVideoController(
  File file, {
  VideoPlayerOptions? videoPlayerOptions,
}) {
  return VideoPlayerController.file(
    file,
    videoPlayerOptions: videoPlayerOptions,
  );
}

Future<void> evictFileImage(String path) {
  return FileImage(File(path)).evict();
}
