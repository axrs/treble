import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'log_policy.dart';

/// A [Wire] that gives one [LogEntry] for each request to a [sink].
///
/// The wire gives the entry when the result arrives. The entry has the
/// request, the result, the time, and the spans of a [Trace]. Thus the
/// sink can group the parts of a request, and send them to one place.
///
/// The [policy] decides which requests the wire logs. The [logMode] of a
/// request comes first.
///
/// ```dart
/// final api = Api(base: base, wire: const HttpWire())
///     .through(RetryWire.decorator())
///     .through(LogWire.decorator(
///       sink: (entry) => reporter.send(entry.describe(), status: entry.status),
///       policy: LogPolicy.ignoreStatus({404}, methods: {HttpMethod.get}),
///     ));
/// ```
///
/// Add the wire last to get one entry for each call. Add it before a
/// `RetryWire` to get one entry for each attempt.
///
/// If [sink] throws, the wire ignores the error. The result of the request
/// does not change. The entry contains secrets, for example the
/// `Authorization` header. Use [LogEntry.describe] for a text without them.
final class LogWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] and gives each entry to
  /// [sink].
  const LogWire(this.origin, {required this.sink, this.policy, this.trace = false});

  /// Returns a [WireDecorator] that makes a [LogWire] with these options.
  static WireDecorator decorator({
    required void Function(LogEntry entry) sink,
    LogPolicy? policy,
    bool trace = false,
  }) =>
      (origin) => LogWire(origin, sink: sink, policy: policy, trace: trace);

  /// The wire that receives the request.
  final Wire origin;

  /// The function that receives each entry.
  final void Function(LogEntry entry) sink;

  /// The rules that decide which requests the wire logs, or `null` to log
  /// each request.
  final LogPolicy? policy;

  /// Whether the wire records a [Trace] of the wires that it wraps.
  ///
  /// A request that already has a [Trace] in its extras also gets its
  /// spans in the entry.
  final bool trace;

  @override
  String get name => 'LogWire';

  @override
  Future<Result<StreamedResponse>> stream(Request request) => _run(request, origin.streamOrSend);

  @override
  Future<Result<Response>> send(Request request) => _run(request, origin.send);

  Future<Result<T>> _run<T extends Object>(Request request, Future<Result<T>> Function(Request request) call) async {
    final mode = modeOf(request);
    if (mode == LogMode.never) return call(request);
    final rules = mode == LogMode.auto ? policy : null;
    if (rules != null && !rules.allowsRequest(request)) return call(request);
    final id = request.extras.get(logId) ?? nextLogId();
    var extras = request.extras.put(logId, id);
    var trace = extras.get(traceKey);
    if (trace == null && this.trace) {
      trace = Trace();
      extras = extras.put(traceKey, trace);
    }
    final watch = Stopwatch()..start();
    final result = await call(request.copyWith(extras: extras));
    final entry = LogEntry(id: id, request: request, result: result, elapsed: watch.elapsed, trace: trace?.spans);
    if (rules == null || rules.allowsResult(entry)) {
      try {
        sink(entry);
      } on Object {
        // The sink failed. The request does not depend on the log.
      }
    }
    return result;
  }
}
