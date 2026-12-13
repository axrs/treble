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
import 'retry_wire.dart';

/// A [Wire] that sends a request again after a failure, with a delay that
/// increases after each attempt.
///
/// The first delay is [delay]. Each next delay is the delay before it,
/// multiplied by [factor]. No delay is longer than [maxDelay]. Then the
/// wire adds a random time from zero to [jitter]. The jitter can make a
/// pause longer than [maxDelay]. The random time stops many clients from
/// sending again at the same time.
///
/// With the default values, the delays are 200 ms, 400 ms, 800 ms, and
/// 1600 ms. Each delay gets a random time from zero to 100 ms.
///
/// The wire uses the same rules as [RetryWire]:
///
/// - The [retryWhen] function decides if the wire sends the request again.
///   The default is [RetryWire.defaultRetryWhen].
/// - The wire does not send again if the body is not repeatable (see
///   [RequestBody.repeatable]).
/// - A cancelled request stops immediately, also during a delay.
/// - The wire retries each method, also `POST` and `PATCH`. Read
///   [RetryWire] before you add this wire to a request that is not safe to
///   send again.
///
/// ```dart
/// request.through(BackoffWire.decorator(delay: const Duration(milliseconds: 100)));
/// ```
final class BackoffWire implements StreamWire {
  /// Creates a wire that sends through [origin] a maximum of [attempts]
  /// times, with a delay that increases between the attempts.
  ///
  /// The [jitter] must be zero or more. The wire uses a negative jitter as
  /// zero. Give a [random] to control the jitter, for example in a test.
  const BackoffWire(
    this.origin, {
    this.attempts = 5,
    this.delay = const Duration(milliseconds: 200),
    this.factor = 2,
    this.maxDelay = const Duration(seconds: 10),
    this.jitter = RetryWire.defaultJitter,
    this.retryWhen = RetryWire.defaultRetryWhen,
    this.random,
  });

  /// Returns a [WireDecorator] that makes a [BackoffWire] with these
  /// options.
  ///
  /// ```dart
  /// request.through(BackoffWire.decorator(attempts: 4));
  /// ```
  static WireDecorator decorator({
    int attempts = 5,
    Duration delay = const Duration(milliseconds: 200),
    num factor = 2,
    Duration maxDelay = const Duration(seconds: 10),
    Duration jitter = RetryWire.defaultJitter,
    bool Function(Result<Response> result) retryWhen = RetryWire.defaultRetryWhen,
    Random? random,
  }) =>
      (origin) => BackoffWire(
        origin,
        attempts: attempts,
        delay: delay,
        factor: factor,
        maxDelay: maxDelay,
        jitter: jitter,
        retryWhen: retryWhen,
        random: random,
      );

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum number of times to send the request.
  final int attempts;

  /// The time to wait before the second attempt, before the jitter.
  final Duration delay;

  /// The number that multiplies the delay after each attempt.
  final num factor;

  /// The longest delay between two attempts, before the jitter.
  final Duration maxDelay;

  /// The longest random time to add to each delay.
  ///
  /// Before each new attempt, the wire adds a different random time from
  /// zero to this value. The two limits are included. A jitter of zero or
  /// less adds no random time.
  final Duration jitter;

  /// Returns `true` if the wire must send the request again after `result`.
  ///
  /// If the function throws, the wire discards the reply and returns an
  /// [UnexpectedFailure].
  final bool Function(Result<Response> result) retryWhen;

  /// The source of the random times for the [jitter].
  ///
  /// If this value is `null`, the wire uses a shared [Random].
  final Random? random;

  /// Returns the delay after the failed attempt number [attempt], before
  /// the jitter. The first attempt has the number 1.
  ///
  /// The delay is never less than zero or more than [maxDelay].
  Duration delayAfter(int attempt) {
    final ceiling = maxDelay.inMicroseconds;
    if (ceiling <= 0) return Duration.zero;
    // Calculate with a double. A large power gives infinity, and not an
    // overflow. Then the clamp gives the ceiling.
    final micros = delay.inMicroseconds * pow(factor.toDouble(), attempt - 1);
    if (micros.isNaN) return Duration.zero;
    return Duration(microseconds: micros.clamp(0, ceiling).floor());
  }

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
    wait: (attempt) => jittered(delayAfter(attempt), jitter, random),
  );
}
