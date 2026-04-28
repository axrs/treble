import 'headers.dart';
import 'http_failure.dart';
import 'result.dart';

/// The reply of a server to a request.
abstract interface class Response {
  /// The HTTP status code.
  int get status;

  /// The HTTP reason phrase.
  String get reason;

  /// The headers of the response.
  Headers get headers;

  /// The body as bytes.
  ///
  /// The transports give the decoded body. For a response with the header
  /// `Content-Encoding: gzip`, the client of the platform decompresses the
  /// body. The `Content-Encoding` header stays in [headers]. The clients of
  /// `dart:io` and of a browser also send `Accept-Encoding: gzip`.
  List<int> get bytes;

  /// The body as UTF-8 text, or a [DecodeFailure].
  Result<String> get text;
}
