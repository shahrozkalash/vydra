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
}) {
  return Image.file(
    file,
    width: width,
    height: height,
    fit: fit,
    gaplessPlayback: gaplessPlayback,
    errorBuilder: errorBuilder,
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
