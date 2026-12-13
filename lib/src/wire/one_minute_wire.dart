import 'dart:async';

import '../core/cancel_token.dart';
import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that stops a request that takes more than one minute.
///
/// The [limit] applies to all the work of [origin], which includes retries.
/// `Timeouts` applies to each call of the transport only. For one limit on
/// all the work, add this wire as the last wire. Then the limit includes all
/// attempts of a `RetryWire`, all redirects of an `AutoRedirectingWire`, and
/// the token fetch of a `TokenAuthWire`. At the limit, the wire cancels the
/// request and returns a [TimeoutFailure] immediately. It does not wait for
/// [origin] to obey the cancel. Thus the limit also applies to a wire that
/// ignores the cancel token, for example a custom wire or a token function.
/// A cancel of the caller also returns a [CancelledFailure] immediately.
final class OneMinuteWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] with a time [limit].
  const OneMinuteWire(this.origin, {this.limit = const Duration(minutes: 1)});

  /// Returns a [WireDecorator] that makes a [OneMinuteWire] with these
  /// options.
  ///
  /// ```dart
  /// request.through(OneMinuteWire.decorator(limit: const Duration(seconds: 10)));
  /// ```
  static WireDecorator decorator({Duration limit = const Duration(minutes: 1)}) =>
      (origin) => OneMinuteWire(origin, limit: limit);

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum time for the request.
  final Duration limit;

  @override
  String get name => 'OneMinuteWire';

  @override
  Future<Result<Response>> send(Request request) async {
    final outer = request.cancelToken;
    if (outer?.isCancelled ?? false) return const Err(CancelledFailure());
    final watch = _Watch(limit, outer);
    try {
      return await watch.race(origin.send(request.copyWith(cancelToken: () => watch.inner)), (_) async {});
    } finally {
      watch.end();
    }
  }

  /// Sends the request, and stops it after the [limit].
  ///
  /// The limit applies to the full transfer, also to the body stream. If
  /// the time ends during the body, the body gives a [TimeoutFailure].
  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    final outer = request.cancelToken;
    if (outer?.isCancelled ?? false) return const Err(CancelledFailure());
    final watch = _Watch(limit, outer);
    final result = await watch.race(
      origin.streamOrSend(request.copyWith(cancelToken: () => watch.inner)),
      (late) => late.discard(),
    );
    switch (result) {
      case Err():
        watch.end();
        return result;
      case Ok(:final value):
        return Ok(
          StreamedResponse(
            status: value.status,
            reason: value.reason,
            headers: value.headers,
            length: value.length,
            body: _watch(value.body, () => watch.expired, watch.end),
          ),
        );
    }
  }

  /// Returns the bytes of [body], and calls [end] one time when the body
  /// closes, fails, or the listener cancels it.
  ///
  /// After the time ends, a [CancelledFailure] becomes a [TimeoutFailure].
  static Stream<List<int>> _watch(Stream<List<int>> body, bool Function() expired, void Function() end) {
    StreamSubscription<List<int>>? subscription;
    var ended = false;
    void finish() {
      if (ended) return;
      ended = true;
      end();
    }

    late final StreamController<List<int>> out;
    out = StreamController<List<int>>(
      onListen: () {
        subscription = body.listen(
          out.add,
          onError: (Object error, StackTrace stack) {
            finish();
            out.addError(
              expired() && error is CancelledFailure ? const TimeoutFailure('The request time was too long.') : error,
              stack,
            );
          },
          onDone: () {
            // The source is at its end. Do not cancel it. See `BodyLimitWire`.
            subscription = null;
            finish();
            unawaited(out.close());
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        finish();
        return subscription?.cancel();
      },
    );
    return out.stream;
  }
}

/// The time limit and the cancel state of one request.
final class _Watch {
  _Watch(Duration limit, this.outer) {
    _timer = Timer(limit, () {
      expired = true;
      _stop(const TimeoutFailure('The request time was too long.'));
      // The request is over. Remove the listener of the caller token, also
      // if the caller never reads the body of a stream.
      end();
    });
    _remove = outer?.onCancel(() => _stop(const CancelledFailure()));
  }

  /// The token of the caller, or `null`.
  final CancelToken? outer;

  /// The token that the wire gives to its origin.
  final CancelToken inner = CancelToken();

  /// Completes with the failure when the time ends or the caller cancels.
  final Completer<HttpFailure> _stopped = Completer<HttpFailure>();

  late final Timer _timer;
  void Function()? _remove;

  /// Whether the time ended.
  bool expired = false;

  void _stop(HttpFailure failure) {
    inner.cancel();
    if (!_stopped.isCompleted) _stopped.complete(failure);
  }

  /// Returns the result of [work], or the failure of a stop if it comes
  /// first. A value that [work] gives after the stop goes to [release].
  Future<Result<T>> race<T>(Future<Result<T>> work, Future<void> Function(T value) release) {
    final done = Completer<Result<T>>();
    work.then(
      (result) {
        if (!done.isCompleted) {
          done.complete(
            expired && result.failureOrNull is CancelledFailure
                ? const Err(TimeoutFailure('The request time was too long.'))
                : result,
          );
        } else if (result case Ok(:final value)) {
          unawaited(release(value).catchError((Object _) {}));
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    unawaited(
      _stopped.future.then((failure) {
        if (!done.isCompleted) done.complete(Err(failure));
      }),
    );
    return done.future;
  }

  /// Stops the timer and the listener of the caller token.
  void end() {
    _timer.cancel();
    _remove?.call();
    _remove = null;
  }
}
