import 'request.dart';
import 'response.dart';
import 'result.dart';
import 'streamed_response.dart';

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

/// A [Wire] that can also give the body of the response as a stream.
///
/// A transport implements [stream] to give the reply when the headers
/// arrive. A wire that wraps a different wire implements [stream] to pass
/// the stream through. Use [WireStreaming.streamOrSend] to call the wire
/// that you wrap.
///
/// A wire that does not implement this interface still works with
/// `Request.stream`. Such a wire reads the full body first, and then gives
/// it as a stream.
abstract interface class StreamWire implements Wire {
  /// Sends [request] and returns the reply when its headers arrive.
  ///
  /// This method must not throw.
  Future<Result<StreamedResponse>> stream(Request request);
}

/// The stream operation for each [Wire].
extension WireStreaming on Wire {
  /// Calls [StreamWire.stream] if this wire is a [StreamWire]. Otherwise
  /// calls [Wire.send] and gives the full body as a stream.
  Future<Result<StreamedResponse>> streamOrSend(Request request) {
    final self = this;
    if (self is StreamWire) return self.stream(request);
    return send(request).then((result) => result.map(StreamedResponse.of));
  }
}

/// A function that wraps the wire `origin` in a new [Wire].
typedef WireDecorator = Wire Function(Wire origin);
