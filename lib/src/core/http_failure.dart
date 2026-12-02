import 'response.dart';
import 'status.dart';

/// The cause of a failed HTTP operation.
///
/// The set of failures is open. Extend this class to report a failure that
/// Treble does not supply, for example from a wire decorator. Make each
/// subclass immutable. A `switch` on a failure must have a default case.
///
/// ```dart
/// final class RateLimitFailure extends HttpFailure {
///   const RateLimitFailure(this.retryAfter)
///     : super('The server refused the request rate.');
///
///   final Duration retryAfter;
///
///   @override
///   bool get retryable => true;
/// }
/// ```
abstract class HttpFailure implements Exception {
  /// Creates a failure with [message] and an optional [cause].
  const HttpFailure(this.message, {this.cause});

  /// The text that describes the failure.
  final String message;

  /// The error that caused the failure, or `null`.
  final Object? cause;

  /// Whether a new attempt to send the request can be successful.
  ///
  /// A wire does not send the request again if this value is `false`.
  bool get retryable => false;

  @override
  String toString() => '$runtimeType: $message';
}

/// A failure to connect to the server or to move data.
final class ConnectionFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const ConnectionFailure(super.message, {super.cause});

  @override
  bool get retryable => true;
}

/// A failure because a limit of `Timeouts` ended: the connect time, the time
/// with no data, or the time of the full request.
final class TimeoutFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const TimeoutFailure(super.message, {super.cause});

  @override
  bool get retryable => true;
}

/// A failure because the caller cancelled the request.
final class CancelledFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const CancelledFailure([super.message = 'The request was cancelled.']) : super(cause: null);
}

/// A failure because a wire, a body, or a function that you give threw an
/// error.
///
/// A wire must not throw. Thus this failure shows a defect in a wire, for
/// example a custom decorator, and not a network problem. A function that
/// you give, for example a handler of `RestResponse.dispatch`, also gives
/// this failure if it throws. It is not [retryable].
final class UnexpectedFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const UnexpectedFailure(super.message, {super.cause});
}

/// A failure because a response body has more bytes than a limit.
///
/// `BodyLimitWire` and `StreamedResponse.read` give this failure. It is not
/// [retryable], because the server sends the same body again.
final class BodyTooLargeFailure extends HttpFailure {
  /// Creates a failure for the [limit] in bytes.
  const BodyTooLargeFailure(this.limit) : super('The response body has more than the limit of bytes.');

  /// The maximum number of bytes.
  final int limit;
}

/// A failure to write a body to a sink, for example a file.
///
/// `StreamedResponse.pipe` and `saveTo` give this failure, for example if
/// the disk is full or the directory does not exist. It is not [retryable],
/// because a new transfer writes to the same sink.
final class SinkFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const SinkFailure(super.message, {super.cause});
}

/// A failure to get the credentials of a request, for example a token.
final class AuthFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const AuthFailure(super.message, {super.cause});
}

/// A failure because the request data is not correct.
final class InvalidRequestFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const InvalidRequestFailure(super.message, {super.cause});
}

/// A failure because a wire did not send a request that does not use HTTPS.
///
/// `HttpsOnlyWire` and `PinnedWire` give this failure. The wire sent
/// nothing. The failure is not [retryable], because a new attempt uses the
/// same address.
final class InsecureRequestFailure extends HttpFailure {
  /// Creates a failure with [message].
  const InsecureRequestFailure([super.message = 'The request does not use HTTPS.']) : super(cause: null);
}

/// A failure to decode data, for example UTF-8, JSON, or XML.
final class DecodeFailure extends HttpFailure {
  /// Creates a failure with [message] and an optional [cause].
  const DecodeFailure(super.message, {super.cause});
}

/// A failure because a response did not agree with an assertion.
final class AssertionFailure extends HttpFailure {
  /// Creates a failure with [message] for [response].
  const AssertionFailure(super.message, {required this.response, super.cause});

  /// The response that did not agree with the assertion.
  final Response response;
}

/// A failure because the status code of a response was not an expected
/// status.
///
/// A `switch` can select a pathway for each status:
///
/// ```dart
/// switch (result) {
///   case Err(failure: StatusFailure(status: 409, :final response)):
///     print('Conflict: ${response.text.valueOrNull}');
///   case Err(:final failure):
///     print('Failed: $failure');
///   case Ok():
///     print('Done');
/// }
/// ```
///
/// This failure is not [retryable]. A status check runs after the wire sent
/// the request. To send a request again for a status, set
/// `RetryWire.retryWhen`.
final class StatusFailure extends AssertionFailure {
  /// Creates a failure for [response] and the [expected] statuses.
  ///
  /// The [expected] text describes the statuses, for example `<201>`. The
  /// default [message] contains the actual and the expected statuses.
  StatusFailure({required super.response, required this.expected, String? message})
    : super(message ?? 'The status ${response.status} is not correct. Expected: $expected.');

  /// The text that describes the expected statuses.
  final String expected;

  /// The status code of the response.
  int get status => response.status;

  /// The class of the status code of the response.
  StatusClass get statusClass => response.statusClass;
}
