/// Web implementation of the small dart:io surface Vydra uses.
/// Files under /vydra-web/documents (projects, settings, imported
/// media, exports) persist in IndexedDB across reloads, with a
/// localStorage fallback for small JSON. Temporary preview renders
/// stay in memory. Blob/data/http media URLs are first-class so
/// browser-picked files can preview and probe.
import 'dart:async';
import 'dart:convert';
// ignore: deprecated_member_use
import 'dart:html' as html;
// ignore: deprecated_member_use
import 'dart:indexed_db' as idb;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

final Map<String, Uint8List> _memFiles = <String, Uint8List>{};
final Set<String> _memDirs = <String>{'/', '/vydra-web'};
final Set<String> _hydrated = <String>{};
final Map<String, String> _objectUrls = <String, String>{};
Future<idb.Database?>? _dbFuture;

bool _isUrlPath(String path) =>
    path.startsWith('blob:') ||
    path.startsWith('data:') ||
    path.startsWith('http://') ||
    path.startsWith('https://');

bool _shouldPersist(String path) =>
    path.startsWith('/vydra-web/documents/');

String _localKey(String path) => 'vydra.web.file.$path';

Future<idb.Database?> _openDb() {
  return _dbFuture ??= () async {
    try {
      final idb.IdbFactory? factory = html.window.indexedDB;
      if (factory == null) return null;
      return await factory.open(
        'vydra-web-files',
        version: 1,
        onUpgradeNeeded: (idb.VersionChangeEvent event) {
          final idb.Database db =
              (event.target as idb.Request).result as idb.Database;
          if (!db.objectStoreNames!.contains('files')) {
            db.createObjectStore('files');
          }
        },
      );
    } catch (_) {
      return null;
    }
  }();
}

Uint8List? _asBytes(Object? value) {
  if (value is Uint8List) return value;
  if (value is ByteBuffer) return value.asUint8List();
  if (value is List) {
    return Uint8List.fromList(
      value.whereType<num>().map((num n) => n.toInt()).toList(),
    );
  }
  return null;
}

Future<Uint8List?> _loadPersisted(String path) async {
  if (_memFiles.containsKey(path)) return _memFiles[path];
  if (!_shouldPersist(path)) return null;
  try {
    final idb.Database? db = await _openDb();
    if (db != null) {
      final Object? value = await db
          .transactionStore('files', 'readonly')
          .objectStore('files')
          .getObject(path);
      final Uint8List? bytes = _asBytes(value);
      if (bytes != null && bytes.isNotEmpty) {
        _hydrated.add(path);
        _memFiles[path] = bytes;
        return bytes;
      }
    }
  } catch (_) {}
  try {
    final String? encoded = html.window.localStorage[_localKey(path)];
    if (encoded != null && encoded.isNotEmpty) {
      final Uint8List bytes = base64Decode(encoded);
      _memFiles[path] = bytes;
      return bytes;
    }
  } catch (_) {}
  return null;
}

Future<void> _persist(String path, Uint8List bytes) async {
  if (!_shouldPersist(path)) return;
  _hydrated.add(path);
  bool stored = false;
  try {
    final idb.Database? db = await _openDb();
    if (db != null) {
      await db
          .transactionStore('files', 'readwrite')
          .objectStore('files')
          .put(Uint8List.fromList(bytes).buffer, path);
      stored = true;
    }
  } catch (_) {}
  if (!stored && bytes.length <= 1024 * 1024) {
    try {
      html.window.localStorage[_localKey(path)] = base64Encode(bytes);
    } catch (_) {}
  }
}

Future<void> _deletePersisted(String path) async {
  if (!_shouldPersist(path)) return;
  try {
    final idb.Database? db = await _openDb();
    if (db != null) {
      await db
          .transactionStore('files', 'readwrite')
          .objectStore('files')
          .delete(path);
    }
  } catch (_) {}
  try {
    html.window.localStorage.remove(_localKey(path));
  } catch (_) {}
}

Future<Uint8List> _readUrlBytes(String path) async {
  if (path.startsWith('data:')) {
    final int comma = path.indexOf(',');
    if (comma < 0) throw const FileSystemException('bad data URL');
    final String meta = path.substring(0, comma);
    final String data = path.substring(comma + 1);
    return meta.contains('base64')
        ? base64Decode(data)
        : Uint8List.fromList(utf8.encode(Uri.decodeComponent(data)));
  }
  final html.HttpRequest request = await html.HttpRequest.request(
    path,
    responseType: 'arraybuffer',
  );
  final Object? response = request.response;
  final Uint8List? bytes = _asBytes(response);
  if (bytes == null) {
    throw const FileSystemException('could not read media URL');
  }
  return bytes;
}

class File implements FileSystemEntity {
  File(this.path);

  @override
  final String path;

  Future<bool> exists() async {
    if (_isUrlPath(path)) return true;
    if (_memFiles.containsKey(path)) return true;
    return await _loadPersisted(path) != null;
  }

  Future<Uint8List> readAsBytes() async {
    final Uint8List? data = _memFiles[path] ?? await _loadPersisted(path);
    if (data != null) return data;
    if (_isUrlPath(path)) return _readUrlBytes(path);
    throw const FileSystemException('not found (web)');
  }

  Future<String> readAsString({Encoding encoding = utf8}) async {
    return encoding.decode(await readAsBytes());
  }

  Future<File> writeAsBytes(List<int> bytes, {bool flush = false}) async {
    final Uint8List data = Uint8List.fromList(bytes);
    _memFiles[path] = data;
    await _persist(path, data);
    return this;
  }

  Future<File> writeAsString(
    String contents, {
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    final Uint8List data = Uint8List.fromList(encoding.encode(contents));
    _memFiles[path] = data;
    await _persist(path, data);
    return this;
  }

  Future<File> create({bool recursive = false}) async {
    _memFiles.putIfAbsent(path, () => Uint8List(0));
    return this;
  }

  Future<File> copy(String newPath) async {
    final Uint8List data = await readAsBytes();
    _memFiles[newPath] = data;
    await _persist(newPath, data);
    return File(newPath);
  }

  Future<File> rename(String newPath) async {
    final Uint8List data = await readAsBytes();
    _memFiles[newPath] = data;
    await _persist(newPath, data);
    _memFiles.remove(path);
    await _deletePersisted(path);
    return File(newPath);
  }

  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _memFiles.remove(path);
    await _deletePersisted(path);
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
        'AI connect is not available in the browser version');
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
        'AI connect is not available in the browser version');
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
  int? cacheWidth,
  int? cacheHeight,
  FilterQuality filterQuality = FilterQuality.high,
}) {
  final String p = file.path;
  final int? decodeW = cacheWidth ??
      (width != null && width.isFinite && width > 0
          ? (width * 2).round()
          : null);
  final int? decodeH = cacheHeight ??
      (height != null && height.isFinite && height > 0
          ? (height * 2).round()
          : null);
  Widget placeholder(BuildContext context, Object error, StackTrace? stack) {
    if (errorBuilder != null) return errorBuilder(context, error, stack);
    return SizedBox(
      width: width,
      height: height,
      child: const ColoredBox(
        color: Color(0xFF262626),
        child: Icon(Icons.image_outlined, color: Color(0xFF8A8F98)),
      ),
    );
  }

  final Uint8List? bytes = _memFiles[p];
  if (bytes != null && bytes.isNotEmpty) {
    return Image.memory(
      bytes,
      width: width,
      height: height,
      fit: fit,
      gaplessPlayback: gaplessPlayback,
      filterQuality: filterQuality,
      cacheWidth: decodeW,
      cacheHeight: decodeH,
      errorBuilder: placeholder,
    );
  }
  if (_isUrlPath(p)) {
    return Image.network(
      p,
      width: width,
      height: height,
      fit: fit,
      gaplessPlayback: gaplessPlayback,
      filterQuality: filterQuality,
      cacheWidth: decodeW,
      cacheHeight: decodeH,
      errorBuilder: placeholder,
    );
  }
  if (_shouldPersist(p)) {
    return FutureBuilder<Uint8List?>(
      future: _loadPersisted(p),
      builder: (BuildContext context, AsyncSnapshot<Uint8List?> snap) {
        final Uint8List? data = snap.data;
        if (data == null || data.isEmpty) {
          return placeholder(context, 'loading', null);
        }
        return Image.memory(
          data,
          width: width,
          height: height,
          fit: fit,
          gaplessPlayback: gaplessPlayback,
          filterQuality: filterQuality,
          cacheWidth: decodeW,
          cacheHeight: decodeH,
          errorBuilder: placeholder,
        );
      },
    );
  }
  return Builder(
    builder: (BuildContext context) =>
        placeholder(context, 'missing', null),
  );
}

String _mimeForPath(String path) {
  final String lower = path.toLowerCase();
  if (lower.endsWith('.mp4') || lower.endsWith('.m4v')) return 'video/mp4';
  if (lower.endsWith('.webm')) return 'video/webm';
  if (lower.endsWith('.mov')) return 'video/quicktime';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.ogg')) return 'audio/ogg';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  return 'application/octet-stream';
}

VideoPlayerController fileVideoController(
  File file, {
  VideoPlayerOptions? videoPlayerOptions,
}) {
  final String p = file.path;
  if (_isUrlPath(p)) {
    return VideoPlayerController.networkUrl(
      Uri.parse(p),
      videoPlayerOptions: videoPlayerOptions,
    );
  }
  final Uint8List? bytes = _memFiles[p];
  if (bytes != null && bytes.isNotEmpty) {
    final String key = '$p|${bytes.length}';
    final String url = _objectUrls.putIfAbsent(
      key,
      () => html.Url.createObjectUrlFromBlob(
        html.Blob(<Object>[bytes], _mimeForPath(p)),
      ),
    );
    return VideoPlayerController.networkUrl(
      Uri.parse(url),
      videoPlayerOptions: videoPlayerOptions,
    );
  }
  // Persisted-but-not-yet-hydrated media: existence checks in the
  // load paths hydrate first; this fallback keeps the controller
  // construction total instead of throwing.
  return VideoPlayerController.networkUrl(
    Uri.parse('https://invalid.local/vydra-web-missing.mp4'),
    videoPlayerOptions: videoPlayerOptions,
  );
}

Future<void> evictFileImage(String path) async {
  final Uint8List? bytes = _memFiles[path];
  if (bytes != null) {
    await MemoryImage(bytes).evict();
  }
}
