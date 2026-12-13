import 'dart:async';
import 'dart:math';

import '../core/cancel_token.dart';

/// Waits for [delay], or until the caller cancels [token].
///
/// Returns `true` after the full delay. Returns `false` if the caller
/// cancels the token first.
Future<bool> pause(Duration delay, CancelToken? token) {
  if (token?.isCancelled ?? false) return Future.value(false);
  final done = Completer<bool>();
  void Function()? remove;
  final timer = Timer(delay, () {
    remove?.call();
    if (!done.isCompleted) done.complete(true);
  });
  remove = token?.onCancel(() {
    if (done.isCompleted) return;
    timer.cancel();
    done.complete(false);
  });
  return done.future;
}

/// The random source that a wire uses when it gets no [Random].
final Random _shared = Random();

/// Returns [delay] plus a random time from zero to [jitter].
///
/// The random time can be zero or equal to [jitter]. If [jitter] is zero
/// or less, the function returns [delay]. If [random] is `null`, the
/// function uses a shared [Random].
Duration jittered(Duration delay, Duration jitter, [Random? random]) {
  final limit = jitter.inMicroseconds;
  if (limit <= 0) return delay;
  // Multiply by limit + 1, so that the result can be equal to the limit.
  final extra = ((random ?? _shared).nextDouble() * (limit + 1)).floor();
  return delay + Duration(microseconds: min(extra, limit));
}
