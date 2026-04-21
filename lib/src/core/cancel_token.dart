import 'dart:async';

/// A signal that cancels a request.
///
/// The token is mutable. It changes state one time only, from active to
/// cancelled. One token can cancel more than one request, also over a long
/// time.
final class CancelToken {
  final Completer<void> _completer = Completer<void>();
  final Set<_Listener> _listeners = {};

  /// Cancels each request that uses this token.
  ///
  /// A second call has no effect.
  void cancel() {
    if (_completer.isCompleted) return;
    _completer.complete();
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      scheduleMicrotask(() {
        // The caller can remove the callback after cancel, before this
        // microtask runs.
        if (!listener.removed) listener.callback();
      });
    }
  }

  /// Whether a caller called [cancel].
  bool get isCancelled => _completer.isCompleted;

  /// A future that completes when a caller calls [cancel].
  ///
  /// Each listener of this future stays until a caller cancels the token. For a
  /// token that many requests use, use [onCancel], and remove the listener
  /// when the request is complete.
  Future<void> get whenCancelled => _completer.future;

  /// Calls [callback] when a caller calls [cancel].
  ///
  /// Returns a function that removes the callback. Call it when the work is
  /// complete, so that a long-lived token does not keep the callback. After
  /// the call, the token does not call [callback], also if a caller
  /// cancelled the token just before. If a
  /// caller cancelled the token before, the token calls [callback] soon.
  ///
  /// The token calls [callback] in the zone of this call. Thus an error in
  /// [callback] goes to the error handler of that zone, not to the code that
  /// calls [cancel]. An error in one callback does not stop other callbacks.
  ///
  /// ```dart
  /// final remove = token.onCancel(() => connection.close());
  /// try {
  ///   await work();
  /// } finally {
  ///   remove();
  /// }
  /// ```
  void Function() onCancel(void Function() callback) {
    final listener = _Listener(Zone.current.bindCallbackGuarded(callback));
    if (isCancelled) {
      // The remove function can still stop the call before this microtask.
      scheduleMicrotask(() {
        if (!listener.removed) listener.callback();
      });
      return () => listener.removed = true;
    }
    _listeners.add(listener);
    return () {
      listener.removed = true;
      _listeners.remove(listener);
    };
  }
}

/// One callback of [CancelToken.onCancel].
///
/// Each callback has its own object. Thus you can add the same function two
/// times, and remove it one time.
final class _Listener {
  _Listener(this.callback);

  final void Function() callback;

  /// Whether the caller removed the callback.
  bool removed = false;
}
