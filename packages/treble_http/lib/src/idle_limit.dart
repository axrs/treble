import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

/// A limit on the time with no data.
///
/// [touch] starts the time again. [stop] stops the time until the next
/// [touch]. If [limit] passes with no [touch], the limit calls [expire] one
/// time. The limit keeps one timer, also for many calls of [touch].
final class IdleLimit {
  /// Creates a limit that calls [expire] after [limit] with no [touch].
  IdleLimit(this.limit, this.expire);

  /// The maximum time with no data.
  final Duration limit;

  /// The function to call when the time ends.
  final void Function() expire;

  final Stopwatch _quiet = Stopwatch();
  Timer? _timer;

  /// Starts the time again.
  void touch() {
    _quiet
      ..reset()
      ..start();
    _timer ??= Timer(limit, _check);
  }

  /// Stops the time until the next [touch].
  void stop() {
    _timer?.cancel();
    _timer = null;
    _quiet.stop();
  }

  void _check() {
    final left = limit - _quiet.elapsed;
    if (left > Duration.zero) {
      _timer = Timer(left, _check);
    } else {
      _timer = null;
      _quiet.stop();
      expire();
    }
  }
}

/// Returns [source] with a call of [touch] when the listener starts, at each
/// part, and at the end.
///
/// The stream keeps the pause of its listener. Thus a transport that waits
/// for the network also stops the parts of [source].
Stream<List<int>> watchStream(Stream<List<int>> source, void Function() touch) {
  StreamSubscription<List<int>>? subscription;
  late final StreamController<List<int>> out;
  out = StreamController<List<int>>(
    sync: true,
    onListen: () {
      touch();
      subscription = source.listen(
        (part) {
          touch();
          out.add(part);
        },
        onError: out.addError,
        onDone: () {
          // The source is at its end. Do not cancel it in `onCancel`. See
          // `_guard` of the transport.
          subscription = null;
          touch();
          unawaited(out.close());
        },
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () => subscription?.cancel(),
  );
  return out.stream;
}

/// Returns [bytes] as a stream of parts of [size] bytes at most.
///
/// A transport takes each part when the network can take it. Thus each part
/// shows progress. Each part is a view of one [Uint8List]. A list that is
/// not a [Uint8List] becomes one copy with one byte for each item, as the
/// `bodyBytes` of a `package:http` request does.
Stream<List<int>> partsOf(List<int> bytes, {int size = 64 * 1024}) {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  return Stream.fromIterable([
    for (var start = 0; start < data.length; start += size)
      Uint8List.sublistView(data, start, min(start + size, data.length)),
  ]);
}
