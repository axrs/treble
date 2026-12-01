import 'dart:async';

import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// A [Wire] that sends a request again after a failure, with a delay that
/// increases after each attempt.
///
/// Treble does not supply this wire. It shows how to write a wire. The
/// `RetryWire` class of Treble uses a constant delay.
final class BackoffWire implements Wire {
  /// Creates a wire that sends through [origin] a maximum of [attempts]
  /// times.
  ///
  /// The first delay is [delay]. Each subsequent delay is the delay before
  /// it, multiplied by [factor]. No delay is longer than [maxDelay].
  const BackoffWire(
    this.origin, {
    this.attempts = 5,
    this.delay = const Duration(milliseconds: 200),
    this.factor = 2,
    this.maxDelay = const Duration(seconds: 10),
  });

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum number of times to send the request.
  final int attempts;

  /// The time to wait before the second attempt.
  final Duration delay;

  /// The number that multiplies the delay after each attempt.
  final num factor;

  /// The longest time to wait between two attempts.
  final Duration maxDelay;

  @override
  Future<Result<Response>> send(Request request) async {
    var wait = delay;
    for (var attempt = 1; ; attempt++) {
      final result = await origin.send(request);
      final again = switch (result) {
        Ok(:final value) => value.status >= 500,
        Err(:final failure) => failure.retryable,
      };
      if (!again || attempt >= attempts || !request.body.repeatable) {
        return result;
      }
      if (!await _pause(wait, request.cancelToken)) {
        return const Err(CancelledFailure());
      }
      wait *= factor;
      if (wait > maxDelay) wait = maxDelay;
    }
  }

  /// Waits for [time]. Returns `false` if the caller cancels [token] first.
  static Future<bool> _pause(Duration time, CancelToken? token) {
    if (token == null) return Future.delayed(time, () => true);
    if (token.isCancelled) return Future.value(false);
    final done = Completer<bool>();
    late final void Function() stopListening;
    final timer = Timer(time, () {
      // Remove the listener. A token can live much longer than one pause.
      stopListening();
      if (!done.isCompleted) done.complete(true);
    });
    stopListening = token.onCancel(() {
      timer.cancel();
      if (!done.isCompleted) done.complete(false);
    });
    return done.future;
  }
}

/// Sends a request to a local mock server that fails three times, and
/// prints the time of each attempt.
Future<void> main() async {
  final container = MkServerContainer()
    ..next(MkAnswer(status: 503, reason: 'Busy'), count: 3)
    ..next(MkAnswer.text(200, 'done'));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final clock = Stopwatch()..start();
  final result = await Request(uri: home, wire: const HttpWire())
      // This wire is nearest to the transport. It logs each attempt.
      .through(
        VerboseWire.decorator(
          log: (message) => print(
            '${clock.elapsedMilliseconds} ms: '
            '${'$message'.split('\n').first}',
          ),
        ),
      )
      // The delays are 100 ms, 200 ms, and 400 ms.
      .through(
        (origin) => BackoffWire(
          origin,
          delay: const Duration(milliseconds: 100),
          maxDelay: const Duration(seconds: 2),
        ),
      )
      .fetch();

  print('Result: ${result.valueOrNull?.text.valueOrNull}');
  print('Queries: ${container.queries}');
  await container.stop();
}
