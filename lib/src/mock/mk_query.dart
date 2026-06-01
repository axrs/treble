import '../core/gzip/gzip.dart';
import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/response.dart';
import '../core/result.dart';

/// An immutable record of a request that a mock container received.
final class MkQuery {
  /// Creates a record from its parts, with a copy of [body].
  MkQuery({
    required this.method,
    required this.uri,
    this.headers = const Headers.empty(),
    List<int> body = const [],
  }) : body = frozenBytes(body);

  /// The HTTP method of the request.
  final HttpMethod method;

  /// The full address of the request.
  final Uri uri;

  /// The headers of the request.
  final Headers headers;

  /// The body as bytes, as the client sent them. The list cannot change.
  ///
  /// For a compressed body, these are the compressed bytes. Use
  /// [decodedBody] to get the bytes before the compression.
  final List<int> body;

  /// The body after the mock removes the gzip compression, or a
  /// [DecodeFailure].
  ///
  /// If the `Content-Encoding` header is `gzip`, the mock decompresses the
  /// [body]. Otherwise this is the [body] with no change.
  Result<List<int>> get decodedBody => decodeContent(body, headers);

  /// The decoded body as text, or a [DecodeFailure].
  ///
  /// The mock decompresses a gzip body first (see [decodedBody]). Thus the
  /// matchers `hasBody` and `hasJson` see the text that the client sent.
  Result<String> get text => decodedBody.andThen((bytes) => decodeText(bytes, charset: charsetOf(headers)));

  @override
  String toString() => 'MkQuery(${method.value} $uri)';
}

/// Returns [body] with the gzip compression of [headers] removed.
///
/// If the `Content-Encoding` header is not `gzip` or `x-gzip`, this function
/// returns [body] with no change. The public libraries do not export it.
Result<List<int>> decodeContent(List<int> body, Headers headers) {
  final encoding = headers.first('content-encoding')?.trim().toLowerCase();
  if (body.isEmpty || (encoding != 'gzip' && encoding != 'x-gzip')) return Ok(body);
  return gzipDecode(body);
}
