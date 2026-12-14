import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'pause.dart';

/// A [Wire] that sends a request again after a failure.
///
/// The [retryWhen] function decides if the wire sends the request again. By
/// default, the wire sends again after one of these results:
///
/// - A failure that is retryable (see [HttpFailure.retryable]), for example
///   a [ConnectionFailure] or a [TimeoutFailure].
/// - A response with a status of 500 or more.
///
/// The wire does not send again if the body is not repeatable (see
/// [RequestBody.repeatable]). A cancelled request stops immediately, also
/// during the [delay].
///
/// The wire retries each method, also `POST` and `PATCH`. A failure or a
/// 5xx reply does not show if the server did the work. For example, the
/// server can save a payment and then fail to reply. Then a new attempt
/// can do the work two times. Decide for each request:
///
/// - Add this wire only to requests that are safe to send again, for
///   example `GET`, `HEAD`, `PUT`, and `DELETE`.
/// - Send a request that is not safe without this wire. Or give it a key
///   that lets the server find a repeated request, for example an
///   `Idempotency-Key` header.
///
/// A new attempt makes the caller wait for the [delay]. Set [retryWhen] to
/// change the rule. This example retries a 503 and a 429 only:
///
/// ```dart
/// RetryWire(
///   origin,
///   retryWhen: (result) => switch (result) {
///     Ok(value: Response(status: 503 || 429)) => true,
///     Ok() => false,
///     Err(:final failure) => failure.retryable,
///   },
/// );
/// ```
final class RetryWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] a maximum of [attempts]
  /// times, with a [delay] between the attempts.
  const RetryWire(
    this.origin, {
    this.attempts = 3,
    this.delay = const Duration(milliseconds: 500),
    this.retryWhen = defaultRetryWhen,
  });

  /// Returns a [WireDecorator] that makes a [RetryWire] with these options.
  ///
  /// ```dart
  /// request.through(RetryWire.decorator(attempts: 5));
  /// ```
  static WireDecorator decorator({
    int attempts = 3,
    Duration delay = const Duration(milliseconds: 500),
    bool Function(Result<Response> result) retryWhen = defaultRetryWhen,
  }) =>
      (origin) => RetryWire(origin, attempts: attempts, delay: delay, retryWhen: retryWhen);

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum number of times to send the request.
  final int attempts;

  /// The time to wait before each new attempt.
  final Duration delay;

  /// Returns `true` if the wire must send the request again after `result`.
  ///
  /// If the function throws, the wire discards the reply and returns an
  /// [UnexpectedFailure].
  final bool Function(Result<Response> result) retryWhen;

  /// Returns `true` for a failure that is retryable, or for a response with
  /// a status of 500 or more.
  static bool defaultRetryWhen(Result<Response> result) => switch (result) {
    Ok(:final value) => value.status >= 500,
    Err(:final failure) => failure.retryable,
  };

  @override
  String get name => 'RetryWire';

  @override
  Future<Result<Response>> send(Request request) => _loop(request, origin.send, (response) => response, (_) async {});

  /// Sends the request, and sends it again in the same conditions as [send].
  ///
  /// The [retryWhen] function receives the status and the headers, but no
  /// body. Before a new attempt, the wire discards the body of the reply.
  @override
  Future<Result<StreamedResponse>> stream(Request request) =>
      _loop(request, origin.streamOrSend, (reply) => reply.head, (reply) => reply.discard());

  Future<Result<T>> _loop<T>(
    Request request,
    Future<Result<T>> Function(Request request) call,
    Response Function(T value) head,
    Future<void> Function(T value) release,
  ) async {
    var attempt = 1;
    while (true) {
      final result = await call(request);
      if (attempt >= attempts || !request.body.repeatable) return result;
      final bool again;
      try {
        again = retryWhen(result.map(head));
      } on Object catch (error) {
        // A wire must not throw. Release the reply, so that its connection
        // does not stay open, and report the defect.
        if (result case Ok(:final value)) await release(value);
        return Err(UnexpectedFailure('The retryWhen function threw an error.', cause: error));
      }
      if (!again) return result;
      if (result case Ok(:final value)) await release(value);
      if (!await pause(delay, request.cancelToken)) {
        return const Err(CancelledFailure());
      }
      attempt++;
    }
  }
}
