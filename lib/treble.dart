/// An HTTP client that returns results and does not throw.
///
/// Create a `Request` with a transport wire, and call `fetch` to get a
/// `Result` with a `Response`. The transports are in separate packages:
/// `treble_http` and `treble_dio`.
library;

export 'src/core/api.dart';
export 'src/core/cancel_token.dart';
export 'src/core/extras.dart';
export 'src/core/headers.dart';
export 'src/core/http_failure.dart';
export 'src/core/http_method.dart';
export 'src/core/request.dart';
export 'src/core/request_body.dart';
export 'src/core/response.dart' hide adoptResponse, charsetOf, decodeText, frozenBytes;
export 'src/core/result.dart';
export 'src/core/status.dart';
export 'src/core/streamed_response.dart';
export 'src/core/trace.dart' hide probe, wireName;
export 'src/core/uri_ext.dart';
export 'src/core/wire.dart';
export 'src/response/json_response.dart';
export 'src/response/response_view.dart';
export 'src/response/response_views.dart';
export 'src/response/rest_response.dart';
export 'src/response/web_linking_response.dart';
export 'src/response/xml_response.dart';
