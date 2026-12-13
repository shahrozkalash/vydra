/// Web-demo shim: real path_provider on Android/iOS; in-memory
/// directories on web (path_provider has no documents dir in a
/// browser). See io_shim.dart.
export 'path_stub.dart' if (dart.library.io) 'path_real.dart';
