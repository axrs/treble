import 'dart:math';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/wire.dart';
import 'pause.dart';
import 'retry_loop.dart';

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
/// A new attempt makes the caller wait for the [delay], plus a random time
/// from zero to the [jitter]. The jitter stops many clients from sending
/// again at the same time. Set [retryWhen] to change the rule. This example retries a 503 and a 429 only:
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
final class RetryWire implements StreamWire {
  /// Creates a wire that sends through [origin] a maximum of [attempts]
  /// times, with a [delay] and a random [jitter] between the attempts.
  ///
  /// The [jitter] must be zero or more. The wire uses a negative jitter as
  /// zero. Give a [random] to control the jitter, for example in a test.
  const RetryWire(
    this.origin, {
    this.attempts = 3,
    this.delay = const Duration(milliseconds: 500),
    this.jitter = defaultJitter,
    this.retryWhen = defaultRetryWhen,
    this.random,
  });

  /// Returns a [WireDecorator] that makes a [RetryWire] with these options.
  ///
  /// ```dart
  /// request.through(RetryWire.decorator(attempts: 5));
  /// ```
  static WireDecorator decorator({
    int attempts = 3,
    Duration delay = const Duration(milliseconds: 500),
    Duration jitter = defaultJitter,
    bool Function(Result<Response> result) retryWhen = defaultRetryWhen,
    Random? random,
  }) =>
      (origin) => RetryWire(
        origin,
        attempts: attempts,
        delay: delay,
        jitter: jitter,
        retryWhen: retryWhen,
        random: random,
      );

  /// The jitter that the wire uses when it gets no jitter.
  static const Duration defaultJitter = Duration(milliseconds: 100);

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum number of times to send the request.
  final int attempts;

  /// The fixed time to wait before each new attempt.
  final Duration delay;

  /// The longest random time to add to the [delay].
  ///
  /// Before each new attempt, the wire adds a different random time from
  /// zero to this value. The two limits are included. A jitter of zero or
  /// less gives a constant delay.
  final Duration jitter;

  /// The source of the random times for the [jitter].
  ///
  /// If this value is `null`, the wire uses a shared [Random].
  final Random? random;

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
  ) => retryLoop(
    request: request,
    attempts: attempts,
    call: call,
    head: head,
    release: release,
    retryWhen: retryWhen,
    wait: (_) => jittered(delay, jitter, random),
  );
}
