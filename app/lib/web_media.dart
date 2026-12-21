/// Browser media bridge: real file picking, downloads and
/// browser-native media rendering on Flutter web; a no-op stub
/// everywhere else so Android behaviour is unchanged.
export 'web_media_stub.dart'
    if (dart.library.html) 'web_media_web.dart';
