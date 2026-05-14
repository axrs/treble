/// The gzip codec of the platform.
///
/// The public libraries do not export this library. On a platform with
/// `dart:io`, it uses the gzip codec of `dart:io`. On a different platform,
/// for example the web, each operation gives a failure.
library;

export 'gzip_none.dart' if (dart.library.io) 'gzip_io.dart';
