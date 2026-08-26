import 'dart:async';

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
