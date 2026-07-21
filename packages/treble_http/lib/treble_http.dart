/// A Treble transport that sends requests with the `package:http` client.
///
/// This library also exports `package:treble/treble.dart`. Thus one import
/// gives the core types and `HttpWire`.
///
/// Set `HttpWire` as the wire of an `Api` or a `Request`. Use
/// `SharedClient` to share one client between many requests.
library;

export 'package:treble/treble.dart';

export 'src/abortable_client.dart' hide trustAbortable;
export 'src/http_wire.dart';
export 'src/shared_client.dart';
