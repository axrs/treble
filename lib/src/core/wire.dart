import 'request.dart';
import 'response.dart';
import 'result.dart';

/// A channel that sends a [Request] and returns a [Response].
///
/// A wire can be a transport, or it can wrap a different wire to change its
/// behaviour.
abstract interface class Wire {
  /// Sends [request] and returns the response or a failure.
  ///
  /// This method must not throw.
  Future<Result<Response>> send(Request request);
}

/// A function that wraps the wire `origin` in a new [Wire].
typedef WireDecorator = Wire Function(Wire origin);
