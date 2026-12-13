import '../core/extras.dart';
import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import 'redactor.dart';
import 'verbose_wire.dart';

/// How a log wire treats one request. See [logMode].
enum LogMode {
  /// The [LogPolicy] of the wire decides. This is the default.
  auto,

  /// The wire logs the request. It does not ask its [LogPolicy].
  always,

  /// The wire does not log the request.
  never,
}

/// The key of the [LogMode] of a request.
///
/// `VerboseWire` and `LogWire` read it.
///
/// ```dart
/// await api.get('health', extras: Extras.of(logMode, LogMode.never));
/// ```
const Extra<LogMode> logMode = Extra('treble.log');

/// The rules that decide if a log wire logs a request.
///
/// The wire asks [request] before it sends the request. If it returns
/// `false`, the wire logs nothing for the request. Then the wire asks
/// [result] when the result arrives. If it returns `false`, the wire does
/// not log the request and its result.
///
/// The [logMode] of a request comes first. With [LogMode.never], the wire
/// logs nothing. With [LogMode.always], the wire does not ask the policy.
///
/// If a rule throws, the wire logs the request. The result of the request
/// does not change.
///
/// ```dart
/// final policy = LogPolicy.skip((r) => r.uri.path.endsWith('/health'))
///     & LogPolicy.ignoreStatus({404}, methods: {HttpMethod.get});
/// ```
final class LogPolicy {
  /// Creates a policy with a [request] rule and a [result] rule. A rule
  /// that is `null` allows each request.
  const LogPolicy({this.request, this.result});

  /// Returns a policy that does not log a result with a status in
  /// [codes]. If [methods] is not `null`, the policy ignores only the
  /// requests with one of these methods.
  ///
  /// ```dart
  /// LogPolicy.ignoreStatus({404}, methods: {HttpMethod.get});
  /// ```
  factory LogPolicy.ignoreStatus(Set<int> codes, {Set<HttpMethod>? methods}) => LogPolicy(
    result: (entry) => !(codes.contains(entry.status) && (methods == null || methods.contains(entry.request.method))),
  );

  /// Returns a policy that does not log a failure whose type is in
  /// [types].
  ///
  /// The type must be the exact type of the failure. A subclass of a type
  /// does not match.
  ///
  /// ```dart
  /// LogPolicy.ignoreFailures({CancelledFailure});
  /// ```
  factory LogPolicy.ignoreFailures(Set<Type> types) =>
      LogPolicy(result: (entry) => !types.contains(entry.failure?.runtimeType));

  /// Returns a policy that logs nothing for a request that [test] accepts.
  /// The wire does not write a start line for it.
  factory LogPolicy.skip(bool Function(Request request) test) => LogPolicy(request: (request) => !test(request));

  /// A policy that logs each request.
  static const LogPolicy all = LogPolicy();

  /// The rule that the wire asks before it sends a request, or `null`.
  final bool Function(Request request)? request;

  /// The rule that the wire asks when the result arrives, or `null`.
  final bool Function(LogEntry entry)? result;

  /// Returns a policy that logs a request only if both policies log it.
  LogPolicy operator &(LogPolicy other) {
    final (first, second) = (this, other);
    return LogPolicy(
      request: (request) => first.allowsRequest(request) && second.allowsRequest(request),
      result: (entry) => first.allowsResult(entry) && second.allowsResult(entry),
    );
  }

  /// Whether the [request] rule allows [request]. An error of the rule
  /// allows it.
  bool allowsRequest(Request request) {
    try {
      return this.request?.call(request) ?? true;
    } on Object {
      return true;
    }
  }

  /// Whether the [result] rule allows [entry]. An error of the rule
  /// allows it.
  bool allowsResult(LogEntry entry) {
    try {
      return result?.call(entry) ?? true;
    } on Object {
      return true;
    }
  }
}

/// One request and its result, for a log.
final class LogEntry {
  /// Creates an entry.
  const LogEntry({required this.request, required this.result, required this.elapsed, this.id, this.trace});

  /// The log id of the request, or `null`. See [logId].
  final int? id;

  /// The request, as the log wire received it.
  final Request request;

  /// The result: a [Response], a [StreamedResponse], or a failure.
  final Result<Object> result;

  /// The time from the send of the request to its result.
  final Duration elapsed;

  /// The spans of the wires, or `null` if the request had no [Trace].
  final List<Span>? trace;

  /// The status code of the response, or `null` for a failure.
  int? get status => switch (result) {
    Ok(value: Response(:final status)) => status,
    Ok(value: StreamedResponse(:final status)) => status,
    _ => null,
  };

  /// The failure, or `null` for a response.
  HttpFailure? get failure => switch (result) {
    Err(:final failure) => failure,
    Ok() => null,
  };

  /// Returns the text of the request, the result, and the trace, without
  /// secrets.
  ///
  /// The text is the same as the text of `VerboseWire`. See
  /// [VerboseWire.hidden], [VerboseWire.hiddenFields], and
  /// [VerboseWire.maxBody].
  String describe({
    Set<String> hidden = VerboseWire.defaultHidden,
    Set<String> hiddenFields = VerboseWire.defaultHiddenFields,
    int maxBody = 2000,
  }) {
    final redactor = Redactor(hidden: hidden, hiddenFields: hiddenFields, maxBody: maxBody);
    return '${id == null ? '' : '#$id '}${redactor.status(result)} (${elapsed.inMilliseconds} ms)\n'
        '${redactor.request(request)}\n\n${redactor.result(result)}${traceText(trace)}';
  }
}

/// Returns the text of [spans] after a blank line, or an empty text.
String traceText(List<Span>? spans) =>
    spans == null || spans.isEmpty ? '' : '\n\ntrace:\n${spans.map((span) => '  $span').join('\n')}';

var _lastId = 0;

/// Returns a new log id. Each id is one more than the last id.
int nextLogId() => ++_lastId;

/// The [LogMode] of [request].
LogMode modeOf(Request request) => request.extras.get(logMode) ?? LogMode.auto;
