import 'extras.dart';
import 'request.dart';
import 'response.dart';
import 'result.dart';
import 'streamed_response.dart';
import 'wire.dart';

/// A [Wire] with a name for a [Trace].
///
/// A trace names a wire with its [name]. A trace names a different wire
/// with its `runtimeType`. A release build or a web build can change the
/// `runtimeType` text. Thus implement this interface for a stable name.
abstract interface class NamedWire implements Wire {
  /// The name of the wire in a trace.
  String get name;
}

/// The key of the [Trace] of a request.
///
/// Put a [Trace] in the extras of a request to record how long each wire
/// takes. Without a trace, the wires record nothing.
///
/// ```dart
/// final trace = Trace();
/// await api.get('users', extras: Extras.of(traceKey, trace));
/// print(trace.spans);
/// ```
const Extra<Trace> traceKey = Extra('treble.trace');

/// The key of the log id of a request.
///
/// `VerboseWire` and `LogWire` set an id. Each [Span] of the request has
/// this id. Thus you can find the spans of one request when requests run
/// in parallel.
const Extra<int> logId = Extra('treble.log.id');

/// The time that one wire took for one call.
final class Span {
  /// Creates a span.
  const Span({
    required this.wire,
    required this.depth,
    required this.total,
    required this.self,
    required this.outcome,
    this.id,
  });

  /// The log id of the request, or `null`. See [logId].
  final int? id;

  /// The name of the wire. See [NamedWire].
  final String wire;

  /// The position of the wire. The first wire that the trace sees is `0`.
  /// The wire that it calls is `1`, and so on.
  final int depth;

  /// The time from the call of the wire to its result. It includes the
  /// time of the wires that it calls.
  final Duration total;

  /// The [total] time without the time of the wires that this wire calls.
  final Duration self;

  /// The status code of the response, or the type of the failure.
  final String outcome;

  @override
  String toString() => '${'  ' * depth}$wire ${total.inMilliseconds} ms (self ${self.inMilliseconds} ms) $outcome';
}

/// A record of the time that each wire of one request takes.
///
/// Put a trace in the extras of a request with [traceKey]. Then each wire
/// of the request adds a [Span] when its call ends. A retry or a redirect
/// adds a span for each call.
///
/// Use one trace for one request.
final class Trace {
  /// Creates an empty trace.
  ///
  /// If [onSpan] is not `null`, the trace gives each span to it when the
  /// call of the wire ends. Use it to find a wire that does not end. If
  /// [onSpan] throws, the trace ignores the error. The result of the
  /// request does not change.
  Trace({this.onSpan});

  /// The function that receives each span when it ends, or `null`.
  final void Function(Span span)? onSpan;

  final List<_Frame> _frames = [];

  /// The spans of the calls that ended, in the sequence of their start.
  List<Span> get spans => List.unmodifiable([for (final frame in _frames) ?frame.span]);

  _Frame _start(String wire, _Frame? parent, int? id) {
    final frame = _Frame(wire, parent == null ? 0 : parent.depth + 1, parent, id);
    _frames.add(frame);
    return frame;
  }

  void _end(_Frame frame, String outcome) {
    final total = frame.watch.elapsed;
    frame.watch.stop();
    frame.parent?.inner += total;
    final span = Span(
      id: frame.id,
      wire: frame.wire,
      depth: frame.depth,
      total: total,
      self: total > frame.inner ? total - frame.inner : Duration.zero,
      outcome: outcome,
    );
    frame.span = span;
    final callback = onSpan;
    if (callback == null) return;
    try {
      callback(span);
    } on Object {
      // The callback failed. The request does not depend on it.
    }
  }

  @override
  String toString() => spans.join('\n');
}

final class _Frame {
  _Frame(this.wire, this.depth, this.parent, this.id);

  final String wire;
  final int depth;
  final _Frame? parent;
  final int? id;
  final Stopwatch watch = Stopwatch()..start();
  Duration inner = Duration.zero;
  Span? span;
}

const Extra<_Frame> _frameKey = Extra('treble.trace.frame');

/// Returns the name of [wire] for a trace.
String wireName(Wire wire) => wire is NamedWire ? wire.name : '${wire.runtimeType}';

/// Returns [wire] in a probe that records a [Span] for each call of a
/// request with a [Trace]. A request without a trace goes straight to
/// [wire].
Wire probe(Wire wire) => wire is _Probe ? wire : _Probe(wire);

final class _Probe implements StreamWire {
  const _Probe(this.inner);

  final Wire inner;

  @override
  Future<Result<Response>> send(Request request) {
    final trace = request.extras.get(traceKey);
    if (trace == null) return inner.send(request);
    return _traced(trace, request, inner.send, (response) => '${response.status}');
  }

  @override
  Future<Result<StreamedResponse>> stream(Request request) {
    final trace = request.extras.get(traceKey);
    if (trace == null) return inner.streamOrSend(request);
    return _traced(trace, request, inner.streamOrSend, (reply) => '${reply.status}');
  }

  Future<Result<T>> _traced<T>(
    Trace trace,
    Request request,
    Future<Result<T>> Function(Request request) call,
    String Function(T value) status,
  ) async {
    final frame = trace._start(wireName(inner), request.extras.get(_frameKey), request.extras.get(logId));
    var outcome = 'threw';
    try {
      final result = await call(request.copyWith(extras: request.extras.put(_frameKey, frame)));
      outcome = switch (result) {
        Ok(:final value) => status(value),
        Err(:final failure) => '${failure.runtimeType}',
      };
      return result;
    } finally {
      trace._end(frame, outcome);
    }
  }
}
