/// A Treble transport that sends requests with the Dio HTTP client.
///
/// This library also exports `package:treble/treble.dart` and
/// `package:treble/wires.dart`. Thus one import gives the core types, the
/// wires, and `DioWire`.
///
/// Set `DioWire` as the wire of an `Api` or a `Request` to use Dio in place
/// of `package:http`.
library;

export 'package:treble/treble.dart';
export 'package:treble/wires.dart';

export 'src/dio_wire.dart';
