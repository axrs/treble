import 'cancel_token.dart';
import 'extras.dart';
import 'headers.dart';
import 'http_method.dart';
import 'request.dart';
import 'request_body.dart';
import 'response.dart';
import 'result.dart';
import 'streamed_response.dart';
import 'uri_ext.dart';
import 'wire.dart';

/// An immutable client for one HTTP API.
///
/// An [Api] keeps the parts that each request to the API shares:
///
/// - the [base] address
/// - the transport [wire]
/// - the [decorators]
/// - the [headers]
/// - the [timeouts]
/// - the [extras]
///
/// Make one [Api] when the app starts, and share it.
///
/// ```dart
/// final api = Api(
///   base: Uri.parse('https://example.com/v1'),
///   wire: const HttpWire(),
///   headers: Headers.of({'Accept': 'application/json'}),
/// ).through(RetryWire.decorator());
///
/// final users = await api.get('users', query: {'page': 2});
/// final created = await api.post('users', body: JsonBody({'name': 'Jeff'}));
/// ```
///
/// Each method returns a [Result] and does not throw. Use [request] to get
/// the [Request]. That method does not send the request.
final class Api {
  /// Creates a client for the API at [base] that [wire] sends.
  ///
  /// The API keeps a copy of [decorators] that cannot change.
  Api({
    required this.base,
    required this.wire,
    this.headers = const Headers.empty(),
    this.timeouts = const Timeouts(),
    List<WireDecorator> decorators = const [],
    this.extras = const Extras.empty(),
  }) : decorators = List.unmodifiable(decorators);

  /// The address that each path starts from.
  final Uri base;

  /// The transport that sends each request.
  final Wire wire;

  /// The headers that each request sends.
  ///
  /// A header of one request replaces the header of the same name.
  final Headers headers;

  /// The time limits of each request.
  final Timeouts timeouts;

  /// The functions that wrap [wire], in the sequence in which they were
  /// added.
  final List<WireDecorator> decorators;

  /// The values that each request carries to its wires.
  ///
  /// A value of one request replaces the value of the same key.
  ///
  /// ```dart
  /// final quiet = api.copyWith(extras: Extras.of(logMode, LogMode.never));
  /// ```
  final Extras extras;

  /// Returns a copy with the given parts replaced.
  Api copyWith({
    Uri? base,
    Wire? wire,
    Headers? headers,
    Timeouts? timeouts,
    List<WireDecorator>? decorators,
    Extras? extras,
  }) => Api(
    base: base ?? this.base,
    wire: wire ?? this.wire,
    headers: headers ?? this.headers,
    timeouts: timeouts ?? this.timeouts,
    decorators: decorators ?? this.decorators,
    extras: extras ?? this.extras,
  );

  /// Returns a copy that also sends each request through the wire that
  /// [decorator] makes.
  ///
  /// Each new wire wraps the wires before it. Thus the last wire that you
  /// add receives the request first.
  Api through(WireDecorator decorator) => copyWith(decorators: [...decorators, decorator]);

  /// Returns the request for [path] with these parts. It does not send the
  /// request.
  ///
  /// This method adds [path] to the path of [base]. The [path] can also have
  /// a query, for example `users?page=2`. A colon is part of the path, for
  /// example `files:search`.
  ///
  /// The [path] cannot change the scheme or the host of [base]. A `..`
  /// segment cannot move the request out of the path of [base] (see
  /// [RequestUri.appendPath]). For a full URI, for example a link from a
  /// response, make a [Request]. The request does not send a fragment, the
  /// text after `#`.
  ///
  /// Each entry of [query] becomes a query parameter. If a value is an
  /// [Iterable], each element becomes one parameter value. The [headers]
  /// replace the API headers of the same name. If [timeouts] is `null`, the
  /// request uses the API [timeouts].
  /// The [extras] replace the API extras of the same key.
  Request request(
    String path, {
    HttpMethod method = HttpMethod.get,
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    RequestBody body = const EmptyBody(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) {
    final hash = path.indexOf('#');
    final local = hash < 0 ? path : path.substring(0, hash);
    final mark = local.indexOf('?');
    var uri = base.appendPath(mark < 0 ? local : local.substring(0, mark));
    final raw = mark < 0 ? '' : local.substring(mark + 1);
    if (raw.isNotEmpty) {
      // Keep the text of the query. Thus a signed query does not change.
      uri = uri.replace(query: uri.query.isEmpty ? raw : '${uri.query}&$raw');
    }
    if (query.isNotEmpty) uri = uri.queryParams(query);
    return Request(
      // A fragment of the base address is not part of the request.
      uri: uri.hasFragment ? uri.removeFragment() : uri,
      method: method,
      headers: _merge(headers),
      body: body,
      timeouts: timeouts ?? this.timeouts,
      wire: wire,
      decorators: decorators,
      cancelToken: cancelToken,
      extras: this.extras.merge(extras),
    );
  }

  /// Sends a request with [method] to [path].
  ///
  /// See [request] for the parts.
  Future<Result<Response>> send(
    HttpMethod method,
    String path, {
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    RequestBody body = const EmptyBody(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => request(
    path,
    method: method,
    query: query,
    headers: headers,
    body: body,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  ).fetch();

  /// Sends a request to [path], and returns the reply when its headers
  /// arrive.
  ///
  /// The body of the reply is a stream. Use it for a large body, for example
  /// a file download. See [request] for the parts.
  ///
  /// ```dart
  /// final saved = await api
  ///     .stream('files/report.pdf')
  ///     .flatMap((s) => s.assertSuccess())
  ///     .flatMap((s) => s.saveTo(File('report.pdf')));
  /// ```
  Future<Result<StreamedResponse>> stream(
    String path, {
    HttpMethod method = HttpMethod.get,
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    RequestBody body = const EmptyBody(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => request(
    path,
    method: method,
    query: query,
    headers: headers,
    body: body,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  ).stream();

  /// Sends a `GET` request to [path].
  Future<Result<Response>> get(
    String path, {
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => send(
    HttpMethod.get,
    path,
    query: query,
    headers: headers,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  );

  /// Sends a `POST` request with [body] to [path].
  Future<Result<Response>> post(
    String path, {
    RequestBody body = const EmptyBody(),
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => send(
    HttpMethod.post,
    path,
    body: body,
    query: query,
    headers: headers,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  );

  /// Sends a `PUT` request with [body] to [path].
  Future<Result<Response>> put(
    String path, {
    RequestBody body = const EmptyBody(),
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => send(
    HttpMethod.put,
    path,
    body: body,
    query: query,
    headers: headers,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  );

  /// Sends a `PATCH` request with [body] to [path].
  Future<Result<Response>> patch(
    String path, {
    RequestBody body = const EmptyBody(),
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => send(
    HttpMethod.patch,
    path,
    body: body,
    query: query,
    headers: headers,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  );

  /// Sends a `DELETE` request to [path].
  Future<Result<Response>> delete(
    String path, {
    RequestBody body = const EmptyBody(),
    Map<String, Object> query = const {},
    Headers headers = const Headers.empty(),
    Timeouts? timeouts,
    CancelToken? cancelToken,
    Extras extras = const Extras.empty(),
  }) => send(
    HttpMethod.delete,
    path,
    body: body,
    query: query,
    headers: headers,
    timeouts: timeouts,
    cancelToken: cancelToken,
    extras: extras,
  );

  /// Returns the API headers with each header of [overrides] in place of the
  /// API header of the same name.
  Headers _merge(Headers overrides) {
    var merged = headers;
    for (final name in overrides.toMap().keys) {
      merged = merged.reset(name);
    }
    return merged.addAll(overrides);
  }
}
