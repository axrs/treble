import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'log_policy.dart';
import 'redactor.dart';

/// A [Wire] that writes each request and each result to a log function.
///
/// The log does not show secrets. The wire writes `<hidden>` in place of
/// the value of each header in [hidden]. It also writes `<hidden>` in place
/// of the user information in the URI, the user name and the password. A
/// user name is often a token, for example in
/// `https://<token>:x-oauth-basic@github.com`. The log shows a maximum of
/// [maxBody] characters of each body.
///
/// The wire also writes `<hidden>` in place of the value of each field in
/// [hiddenFields]. A field is a query parameter or a field in the fragment
/// of the URI. A field of a [FormBody] and a key of a JSON object are also
/// fields. The wire finds the fields in these bodies:
///
/// - a [JsonBody]
/// - a [FormBody]
/// - a response body with a JSON or form `Content-Type`
///
/// A header value can also contain a URI, for example the `Location` of a
/// redirect or a `Link`. The wire hides the fields in the query and in the
/// fragment of such a URI, and its user information.
///
/// If [log] throws, or the wire cannot make a log message, the wire ignores
/// the error. The result of the request
/// does not change.
///
/// The log of a different body shows the body as it is. Thus do not log a
/// body that contains a secret in a different format.
///
/// By default, the wire writes two messages for each request: the request
/// before it sends it, and the result when it arrives. These options change
/// the messages:
///
/// - [policy] decides which requests the wire logs. The [logMode] of a
///   request comes first.
/// - [announce] writes a short start line with a log id, and one end
///   message with the request and the result.
/// - [trace] adds the time of each wire to the end message.
///
/// ```dart
/// api.through(VerboseWire.decorator(
///   log: logger.info,
///   policy: LogPolicy.ignoreStatus({404}, methods: {HttpMethod.get}),
///   announce: true,
///   trace: true,
/// ));
/// ```
///
/// For one entry for each request, for example to send to a report
/// service, use `LogWire`.
final class VerboseWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] and writes to [log].
  const VerboseWire(
    this.origin, {
    this.log = print,
    this.hidden = defaultHidden,
    this.hiddenFields = defaultHiddenFields,
    this.maxBody = 2000,
    this.policy,
    this.announce = false,
    this.trace = false,
  });

  /// Returns a [WireDecorator] that makes a [VerboseWire] with these options.
  ///
  /// ```dart
  /// request.through(VerboseWire.decorator(log: logger.info));
  /// ```
  static WireDecorator decorator({
    void Function(Object? message) log = print,
    Set<String> hidden = defaultHidden,
    Set<String> hiddenFields = defaultHiddenFields,
    int maxBody = 2000,
    LogPolicy? policy,
    bool announce = false,
    bool trace = false,
  }) =>
      (origin) => VerboseWire(
        origin,
        log: log,
        hidden: hidden,
        hiddenFields: hiddenFields,
        maxBody: maxBody,
        policy: policy,
        announce: announce,
        trace: trace,
      );

  /// The fields whose values the log does not show, by default.
  static const Set<String> defaultHiddenFields = {
    'password',
    'passwd',
    'secret',
    'client_secret',
    'token',
    'access_token',
    'refresh_token',
    'id_token',
    'api_key',
    'private_key',
    'secret_key',
    'auth_token',
    'session_token',
    'session_id',
    'client_assertion',
    'code_verifier',
    'credential',
    'credentials',
    'otp',
  };

  /// The headers whose values the log does not show, by default.
  static const Set<String> defaultHidden = {
    'authorization',
    'proxy-authorization',
    'cookie',
    'set-cookie',
    'x-api-key',
    'x-auth-token',
    'x-access-token',
    'x-csrf-token',
    'x-xsrf-token',
    'api-key',
    'x-goog-api-key',
    'x-amz-security-token',
    'private-token',
    'x-vault-token',
    'x-session-token',
    'x-refresh-token',
    'ocp-apim-subscription-key',
    'x-functions-key',
  };

  /// The wire that receives the request.
  final Wire origin;

  /// The function that receives each log message.
  final void Function(Object? message) log;

  /// The names of the headers whose values the log does not show.
  ///
  /// The comparison of names ignores letter case and each character that
  /// is not a letter or a digit. Thus `x-api-key` also hides `X_Api_Key`.
  final Set<String> hidden;

  /// The names of the fields whose values the log does not show.
  ///
  /// The comparison of names ignores letter case and each character that
  /// is not a letter or a digit. Thus `access_token` also hides
  /// `accessToken` and `access-token`.
  final Set<String> hiddenFields;

  /// The maximum number of characters of a body in the log.
  ///
  /// A negative value is the same as `0`.
  final int maxBody;

  /// The rules that decide which requests the wire logs, or `null` to log
  /// each request.
  ///
  /// With a policy, the wire writes nothing before the result, unless
  /// [announce] is `true`. Then it writes the request and the result if the
  /// policy allows them. The [logMode] of a request comes before the
  /// policy.
  final LogPolicy? policy;

  /// Whether the wire writes a short start line before it sends a request.
  ///
  /// The start line has the log id of the request, the method, and the
  /// URI, for example `#17 → GET https://example.com/users`. The end
  /// message has the same id, the request, and the result. If the [policy]
  /// does not log the result, the end message is one short line, for
  /// example `#17 ← 404 Not Found not logged (38 ms)`.
  final bool announce;

  /// Whether the wire records a [Trace] of the wires that it wraps.
  ///
  /// The wire adds the spans to the end message. A request that already
  /// has a [Trace] in its extras also gets its spans in the log.
  final bool trace;

  @override
  String get name => 'VerboseWire';

  @override
  Future<Result<StreamedResponse>> stream(Request request) => _run(request, origin.streamOrSend);

  @override
  Future<Result<Response>> send(Request request) => _run(request, origin.send);

  Redactor get _redactor => Redactor(hidden: hidden, hiddenFields: hiddenFields, maxBody: maxBody);

  Future<Result<T>> _run<T extends Object>(Request request, Future<Result<T>> Function(Request request) call) async {
    final mode = modeOf(request);
    if (mode == LogMode.never) return call(request);
    final rules = mode == LogMode.auto ? policy : null;
    if (rules != null && !rules.allowsRequest(request)) return call(request);
    var extras = request.extras;
    int? id;
    if (announce) {
      id = extras.get(logId) ?? nextLogId();
      extras = extras.put(logId, id);
    }
    var trace = extras.get(traceKey);
    if (trace == null && this.trace) {
      trace = Trace();
      extras = extras.put(traceKey, trace);
    }
    final redactor = _redactor;
    if (announce) {
      _write(() => '#$id → ${redactor.line(request)}');
    } else if (rules == null) {
      _write(() => redactor.request(request));
    }
    final watch = Stopwatch()..start();
    final result = await call(identical(extras, request.extras) ? request : request.copyWith(extras: extras));
    final elapsed = watch.elapsed;
    if (rules != null) {
      final entry = LogEntry(id: id, request: request, result: result, elapsed: elapsed, trace: trace?.spans);
      if (!rules.allowsResult(entry)) {
        if (announce) _write(() => '#$id ← ${redactor.status(result)} not logged (${elapsed.inMilliseconds} ms)');
        return result;
      }
    }
    if (announce) {
      _write(
        () =>
            '#$id ← ${redactor.status(result)} (${elapsed.inMilliseconds} ms)\n'
            '${redactor.request(request)}\n\n${redactor.result(result)}${traceText(trace?.spans)}',
      );
    } else {
      if (rules != null) _write(() => redactor.request(request));
      _write(() => '${redactor.result(result)}${traceText(trace?.spans)}');
    }
    return result;
  }

  /// Makes the log message with [message] and gives it to [log]. An error
  /// of either function does not change the result of the request.
  void _write(String Function() message) {
    try {
      log(message());
    } on Object {
      // The log failed. The request does not depend on the log.
    }
  }
}
