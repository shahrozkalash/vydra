/// Web stubs for the small dart:io surface Vydra uses, so the Flutter
/// web demo compiles and navigates in a browser. Files live in memory
/// only (projects/settings/jobs JSON survive the session, nothing is
/// persisted or exported). Native processing does NOT run on web —
/// Platform.isAndroid is false everywhere, which already routes the
/// app down its non-native paths.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

final Map<String, Uint8List> _memFiles = <String, Uint8List>{};
final Set<String> _memDirs = <String>{'/', '/vydra-web'};

class File implements FileSystemEntity {
  File(this.path);

  @override
  final String path;

  Future<bool> exists() async => _memFiles.containsKey(path);

  Future<Uint8List> readAsBytes() async {
    final Uint8List? data = _memFiles[path];
    if (data == null) {
      throw const FileSystemException('not found (web demo)');
    }
    return data;
  }

  Future<String> readAsString({Encoding encoding = utf8}) async {
    return encoding.decode(await readAsBytes());
  }

  Future<File> writeAsBytes(List<int> bytes, {bool flush = false}) async {
    _memFiles[path] = Uint8List.fromList(bytes);
    return this;
  }

  Future<File> writeAsString(
    String contents, {
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    _memFiles[path] = Uint8List.fromList(encoding.encode(contents));
    return this;
  }

  Future<File> create({bool recursive = false}) async {
    _memFiles.putIfAbsent(path, () => Uint8List(0));
    return this;
  }

  Future<File> copy(String newPath) async {
    _memFiles[newPath] = await readAsBytes();
    return File(newPath);
  }

  Future<File> rename(String newPath) async {
    _memFiles[newPath] = await readAsBytes();
    _memFiles.remove(path);
    return File(newPath);
  }

  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _memFiles.remove(path);
    return this;
  }

  Future<int> length() async => (await readAsBytes()).length;

  Directory get parent {
    final int i = path.lastIndexOf('/');
    return Directory(i <= 0 ? '/' : path.substring(0, i));
  }
}

class Directory implements FileSystemEntity {
  Directory(this.path);

  @override
  final String path;

  Future<bool> exists() async => _memDirs.contains(path);

  Future<Directory> create({bool recursive = false}) async {
    _memDirs.add(path);
    return this;
  }

  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _memDirs.remove(path);
    return this;
  }

  Directory get parent {
    final int i = path.lastIndexOf('/');
    return Directory(i <= 0 ? '/' : path.substring(0, i));
  }
}

/// Common supertype so File.delete/Directory.delete signatures match.
abstract class FileSystemEntity {
  String get path;
}

class FileSystemException implements Exception {
  const FileSystemException([this.message = '']);

  final String message;

  @override
  String toString() => 'FileSystemException: $message';
}

class SocketException implements Exception {
  const SocketException([this.message = '']);

  final String message;

  @override
  String toString() => 'SocketException: $message';
}

class HandshakeException implements Exception {
  const HandshakeException([this.message = '']);

  final String message;

  @override
  String toString() => 'HandshakeException: $message';
}

class Platform {
  static bool get isAndroid => false;
  static bool get isIOS => false;
  static bool get isMacOS => false;
  static bool get isWindows => false;
  static bool get isLinux => false;
  static bool get isFuchsia => false;
  static String get operatingSystem => 'web';
  static Map<String, String> get environment => const <String, String>{};
}

class ContentType {
  const ContentType(this.mimeType);

  final String mimeType;

  static const ContentType json = ContentType('application/json');
  static const ContentType text = ContentType('text/plain');
}

class HttpHeaders {
  ContentType? contentType;

  final Map<String, String> _values = <String, String>{};

  void set(String name, Object value) {
    _values[name] = '$value';
  }
}

class HttpClientRequest {
  final HttpHeaders headers = HttpHeaders();

  void write(Object? object) {}

  Future<HttpClientResponse> close() async {
    throw const SocketException(
        'AI connect is not available in the web demo');
  }
}

class HttpClientResponse extends Stream<List<int>> {
  int get statusCode => 0;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return const Stream<List<int>>.empty().listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

/// Web demo: no dart:io HTTP. postUrl throws SocketException, which
/// ai_connect already catches and turns into a plain "couldn't be
/// reached" message.
class HttpClient {
  Duration? connectionTimeout;

  Future<HttpClientRequest> postUrl(Uri url) async {
    throw const SocketException(
        'AI connect is not available in the web demo');
  }

  void close({bool force = false}) {}
}

Widget fileImage(
  File file, {
  double? width,
  double? height,
  BoxFit? fit,
  bool gaplessPlayback = false,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  final String p = file.path;
  final bool loadable =
      p.startsWith('http://') || p.startsWith('https://') ||
          p.startsWith('blob:') || p.startsWith('data:');
  return Image.network(
    loadable ? p : 'https://invalid.local/vydra-web-demo.png',
    width: width,
    height: height,
    fit: fit,
    gaplessPlayback: gaplessPlayback,
    errorBuilder: errorBuilder ??
        (BuildContext context, Object error, StackTrace? stack) =>
            SizedBox(
              width: width,
              height: height,
              child: const ColoredBox(
                color: Color(0xFF23262D),
                child: Icon(Icons.image_outlined, color: Color(0xFF8A8F98)),
              ),
            ),
  );
}

VideoPlayerController fileVideoController(
  File file, {
  VideoPlayerOptions? videoPlayerOptions,
}) {
  final String p = file.path;
  final bool loadable =
      p.startsWith('http://') || p.startsWith('https://') ||
          p.startsWith('blob:');
  return VideoPlayerController.networkUrl(
    Uri.parse(loadable ? p : 'https://invalid.local/vydra-web-demo.mp4'),
    videoPlayerOptions: videoPlayerOptions,
  );
}

Future<void> evictFileImage(String path) async {}
