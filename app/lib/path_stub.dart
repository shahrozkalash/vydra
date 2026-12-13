/// Web: pretend app directories exist; io_stub keeps files in memory.
import 'io_stub.dart';

Future<Directory> getApplicationDocumentsDirectory() async =>
    Directory('/vydra-web/documents').create(recursive: true);

Future<Directory> getApplicationCacheDirectory() async =>
    Directory('/vydra-web/cache').create(recursive: true);

Future<Directory> getTemporaryDirectory() async =>
    Directory('/vydra-web/tmp').create(recursive: true);
