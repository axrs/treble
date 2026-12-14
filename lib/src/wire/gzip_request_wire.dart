import '../core/gzip/gzip.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that compresses each large request body with gzip.
///
/// The wire puts the body of a request in a [GzipBody] if the body has
/// [minBytes] bytes or more. A stream with no known length is also
/// compressed. The wire does not change a request in these conditions:
///
/// - The request has no body.
/// - The request has a `Content-Encoding` header.
/// - The body is a [GzipBody], or it has a content encoding already.
/// - The platform has no gzip codec, for example the web.
///
/// Use this wire only for a server that accepts gzip request bodies. A
/// server that does not accept them usually replies with status 415.
///
/// ```dart
/// final api = Api(base: home, wire: const HttpWire())
///     .through(GzipRequestWire.decorator(minBytes: 4096));
/// ```
///
/// The transports decode a gzip response without this wire. See
/// `Response.bytes`.
final class GzipRequestWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] and compresses each body
  /// that has [minBytes] bytes or more.
  const GzipRequestWire(this.origin, {this.minBytes = 1024, this.level = 6});

  /// Returns a [WireDecorator] that makes a [GzipRequestWire] with these
  /// options.
  static WireDecorator decorator({int minBytes = 1024, int level = 6}) =>
      (origin) => GzipRequestWire(origin, minBytes: minBytes, level: level);

  /// The wire that receives the request.
  final Wire origin;

  /// The smallest body, in bytes, that the wire compresses.
  ///
  /// A small body can become larger with gzip. Thus the wire does not
  /// compress a body that has fewer bytes.
  final int minBytes;

  /// The compression level, from 1 (fast) to 9 (small).
  final int level;

  @override
  String get name => 'GzipRequestWire';

  @override
  Future<Result<Response>> send(Request request) => origin.send(_prepare(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) => origin.streamOrSend(_prepare(request));

  Request _prepare(Request request) {
    final body = request.body;
    if (!gzipSupported || body is EmptyBody || body is GzipBody || request.headers.contains('Content-Encoding')) {
      return request;
    }
    final int? length;
    if (body is StreamBody) {
      length = body.length;
    } else if (!body.repeatable) {
      // Do not encode a body that can give its data one time only. Check
      // its content encoding and its size when the transport encodes it.
      return request.copyWith(
        body: _GzipUnlessEncoded(body, level, minBytes),
        headers: request.headers.reset('Content-Length'),
      );
    } else {
      // Encode one time to find the size. A failure goes to the transport,
      // which reports it.
      final encoded = body.encode().valueOrNull;
      if (encoded == null || encoded.contentEncoding != null) return request;
      length = encoded.length;
    }
    if (length != null && length < minBytes) return request;
    // A Content-Length header gives the size before compression. The
    // transport sets the correct size of the compressed body.
    return request.copyWith(
      body: GzipBody(body, level: level),
      headers: request.headers.reset('Content-Length'),
    );
  }
}

/// A body that compresses [body] with gzip, unless [body] has a content
/// encoding already, or has fewer than [minBytes] bytes. Then it gives the
/// data of [body] with no change.
///
/// The wire uses it for a body that can give its data one time only. Thus
/// the wire cannot check the content encoding and the size before the
/// transport encodes the body.
final class _GzipUnlessEncoded extends RequestBody {
  const _GzipUnlessEncoded(this.body, this.level, this.minBytes);

  final RequestBody body;
  final int level;
  final int minBytes;

  @override
  bool get repeatable => body.repeatable;

  @override
  Result<EncodedBody> encode() => switch (body.encode()) {
    Err(:final failure) => Err(failure),
    Ok(:final value) when value.contentEncoding != null => Ok(value),
    // A stream with no known length is compressed.
    Ok(:final value) when (value.length ?? minBytes) < minBytes => Ok(value),
    Ok(:final value) => GzipBody(_Encoded(value), level: level).encode(),
  };

  @override
  String toString() => '<gzip> $body';
}

/// A body that gives data that a body encoded before.
final class _Encoded extends RequestBody {
  const _Encoded(this.data);

  final EncodedBody data;

  @override
  Result<EncodedBody> encode() => Ok(data);
}
