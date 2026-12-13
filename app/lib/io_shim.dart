/// Web-demo shim (2026-12-13): on Android/iOS this re-exports the real
/// dart:io unchanged; on web (no dart:io) it exports in-memory stubs so
/// the UI can run in a browser (Safari demo for Sheroz's brother).
/// Native processing/export still only works in the Android app.
export 'io_stub.dart' if (dart.library.io) 'io_real.dart';
