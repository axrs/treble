import 'dart:convert';

import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/response.dart';
import '../core/result.dart';

/// An immutable answer that a mock container gives to a request.
final class MkAnswer {
  /// Creates an answer from its parts, with a copy of [body].
  ///
  /// A later change to [body] does not change the answer. If [reason] is
  /// `null`, the answer uses the standard reason of [status], for example
  /// `Not Found` for 404. For a status with no standard reason, the reason
  /// is empty.
  MkAnswer({
    this.status = 200,
    String? reason,
    this.headers = const Headers.empty(),
    List<int> body = const [],
  }) : reason = reason ?? standardReason(status),
       body = frozenBytes(body);

  /// Creates an answer with [status] and the UTF-8 bytes of [body].
  factory MkAnswer.text(int status, String body) =>
      MkAnswer(status: status, body: utf8.encode(body));

  /// Creates an answer with [status] and [json] encoded as a JSON body.
  ///
  /// The answer has the header `Content-Type: application/json`.
  factory MkAnswer.json(int status, Object? json) => MkAnswer(
    status: status,
    headers: Headers.of({'Content-Type': 'application/json'}),
    body: utf8.encode(jsonEncode(json)),
  );

  /// The HTTP status code.
  final int status;

  /// The HTTP reason phrase.
  final String reason;

  /// The headers of the answer.
  final Headers headers;

  /// The body as bytes. The list cannot change.
  final List<int> body;

  /// The body as UTF-8 text, or a [DecodeFailure].
  Result<String> get text => decodeText(body, charset: charsetOf(headers));

  /// Returns a copy with the given parts replaced.
  ///
  /// If you change [status] and do not give [reason], the copy uses the
  /// standard reason of the new status.
  MkAnswer copyWith({
    int? status,
    String? reason,
    Headers? headers,
    List<int>? body,
  }) => MkAnswer(
    status: status ?? this.status,
    reason: reason ?? (status == null ? this.reason : null),
    headers: headers ?? this.headers,
    body: body ?? this.body,
  );

  @override
  String toString() => 'MkAnswer($status $reason)';

  /// Returns the standard reason phrase of [status], or an empty text.
  static String standardReason(int status) => _reasons[status] ?? '';

  static const Map<int, String> _reasons = {
    100: 'Continue',
    101: 'Switching Protocols',
    200: 'OK',
    201: 'Created',
    202: 'Accepted',
    203: 'Non-Authoritative Information',
    204: 'No Content',
    205: 'Reset Content',
    206: 'Partial Content',
    300: 'Multiple Choices',
    301: 'Moved Permanently',
    302: 'Found',
    303: 'See Other',
    304: 'Not Modified',
    307: 'Temporary Redirect',
    308: 'Permanent Redirect',
    400: 'Bad Request',
    401: 'Unauthorized',
    402: 'Payment Required',
    403: 'Forbidden',
    404: 'Not Found',
    405: 'Method Not Allowed',
    406: 'Not Acceptable',
    407: 'Proxy Authentication Required',
    408: 'Request Timeout',
    409: 'Conflict',
    410: 'Gone',
    411: 'Length Required',
    412: 'Precondition Failed',
    413: 'Content Too Large',
    414: 'URI Too Long',
    415: 'Unsupported Media Type',
    416: 'Range Not Satisfiable',
    417: 'Expectation Failed',
    421: 'Misdirected Request',
    422: 'Unprocessable Content',
    425: 'Too Early',
    426: 'Upgrade Required',
    428: 'Precondition Required',
    429: 'Too Many Requests',
    431: 'Request Header Fields Too Large',
    451: 'Unavailable For Legal Reasons',
    500: 'Internal Server Error',
    501: 'Not Implemented',
    502: 'Bad Gateway',
    503: 'Service Unavailable',
    504: 'Gateway Timeout',
    505: 'HTTP Version Not Supported',
  };
}
