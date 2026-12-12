import 'cancel_token.dart';
import 'extras.dart';
import 'headers.dart';
import 'http_failure.dart';
import 'http_method.dart';
import 'request_body.dart';
import 'response.dart';
import 'result.dart';
import 'streamed_response.dart';
import 'trace.dart';
import 'uri_ext.dart';
import 'wire.dart';

/// The time limits of a request.
///
/// | Limit | Other names | What it limits |
/// | --- | --- | --- |
/// | [connect] | connection timeout | The time to open a connection. |
/// | [socket] | read timeout, idle timeout, `SO_TIMEOUT` | The time with no data between the client and the server. |
/// | [request] | total timeout of one attempt | The time of one full request and response. |
///
/// A transport gives a [TimeoutFailure] if a limit ends.
///
/// The transport applies the limits to each call. A wire that calls the
/// transport again starts new limits for each call. Examples are each
/// attempt of `RetryWire`, each redirect of `AutoRedirectingWire`, and the
/// check of `ETagCheckingWire`. The work of a wire before the call, for
/// example the token fetch of `TokenAuthWire`, has no limit of this class.
/// For one limit on all of this work, add a `OneMinuteWire` as the last
/// wire.
///
/// ```dart
/// const timeouts = Timeouts(
///   connect: Duration(seconds: 5),
///   socket: Duration(seconds: 15),
///   request: Duration(minutes: 1),
/// );
/// ```
///
/// A client can also have limits of its own, for example the
/// `connectTimeout` of `pooledClient` in `treble_http`, or the
/// `BaseOptions` of a `Dio` client. These limits also apply.
final class Timeouts {
  /// Creates time limits. A `null` value means no limit.
  ///
  /// Each limit must be more than zero. A limit of zero or less is not
  /// "no limit". [Request.validate] refuses it, and the transports give an
  /// [InvalidRequestFailure].
  ///
  /// The [read] argument is an old name of [request]. If you supply both,
  /// [request] wins.
  const Timeouts({
    this.connect,
    this.socket,
    Duration? request,
    @Deprecated('Use request. It is the same limit.') Duration? read,
  }) : request = request ?? read;

  /// The maximum time to open a connection, or `null`.
  ///
  /// The time includes the TLS handshake. If the client uses a connection
  /// that is already open, this limit does not apply.
  ///
  /// `DioWire` applies this limit for each request. The time also includes
  /// the wait for a free connection of the pool. `HttpWire` applies it only
  /// to a client that it creates, on a platform with `dart:io`. For a client
  /// that you supply, set the limit on the client, for example with
  /// `pooledClient(connectTimeout: ...)`. In a browser, the browser controls
  /// this time.
  final Duration? connect;

  /// The maximum time with no data between the client and the server, or
  /// `null`.
  ///
  /// The time starts again each time that a part of the data moves. It
  /// applies while the client sends the request body, while it waits for
  /// the response headers, and while it receives the response body. It does
  /// not apply while your code does not read the response body, for example
  /// while it pauses the stream of `Request.stream`.
  ///
  /// The time starts when the transport starts to send the request. For
  /// `HttpWire`, this is when the client starts to read the request body,
  /// which an `IOClient` does after it connects. A client that reads the full
  /// body before it connects, for example a `RetryClient` or a browser
  /// client, starts the time early. Then the time also includes the connect
  /// time. For `DioWire`, the time starts when the wire calls Dio. Thus it
  /// also includes the time of the interceptors of the client, the wait for
  /// a free connection, and the connect time.
  ///
  /// The transport sees only the data of the request that it sends. A
  /// client that sends again or follows a redirect by itself does not show
  /// these steps. Examples are `AbortableClient.retry` and a transport with
  /// `followRedirects: true`. Then the time includes each attempt, each
  /// wait between attempts, and each redirect, also if the server replies
  /// at once each time. Use `RetryWire` and `AutoRedirectingWire` in their
  /// place. Each of their calls starts the time again.
  ///
  /// Use this limit for a long download. It stops a transfer that stalls,
  /// but not a transfer that is slow and continues.
  final Duration? socket;

  /// The maximum time of one full request, or `null`.
  ///
  /// The time includes the time to connect, to send the request, and to
  /// receive the full response, also the body of `Request.stream`.
  ///
  /// The limit applies to each call of the transport, not to the work of
  /// the wires. For example, a `RetryWire` with three attempts can take
  /// three times this limit, and its waits between the attempts. For a limit
  /// on all attempts, redirects, and token fetches, add a `OneMinuteWire`
  /// as the last wire.
  final Duration? request;

  /// The maximum time of the full request, or `null`.
  @Deprecated('Use request. It is the same limit.')
  Duration? get read => request;

  /// Returns a copy with the given limits replaced.
  ///
  /// Each argument is a function that returns the new limit. The function can
  /// return `null` to remove the limit. An argument that you do not supply
  /// keeps the current limit. The [read] argument is an old name of
  /// [request].
  ///
  /// ```dart
  /// final noLimit = timeouts.copyWith(request: () => null);
  /// ```
  Timeouts copyWith({
    Duration? Function()? connect,
    Duration? Function()? socket,
    Duration? Function()? request,
    @Deprecated('Use request. It is the same limit.') Duration? Function()? read,
  }) => Timeouts(
    connect: connect == null ? this.connect : connect(),
    socket: socket == null ? this.socket : socket(),
    request: switch ((request, read)) {
      (final change?, _) => change(),
      (null, final change?) => change(),
      (null, null) => this.request,
    },
  );
}

/// An immutable HTTP request.
///
/// The [wire] is the transport that sends the request on the network. For
/// example, use `HttpWire` from `treble_http` or `DioWire` from `treble_dio`.
/// Use [copyWith] to change a part. Use [through] to add a wire. Use [fetch]
/// to send the request.
///
/// ```dart
/// final base = Request(uri: Uri.parse('https://example.com'), wire: const HttpWire());
/// final result = await base
///     .copyWith(method: HttpMethod.post, body: const TextBody('hello'))
///     .fetch();
/// ```
final class Request {
  /// Creates a request for [uri] that [wire] sends.
  ///
  /// The request keeps a copy of [decorators] that cannot change.
  Request({
    required this.uri,
    this.method = HttpMethod.get,
    this.headers = const Headers.empty(),
    this.body = const EmptyBody(),
    this.timeouts = const Timeouts(),
    required this.wire,
    List<WireDecorator> decorators = const [],
    this.cancelToken,
    this.redirectedFrom,
    this.extras = const Extras.empty(),
  }) : decorators = List.unmodifiable(decorators);

  /// The address of the resource.
  final Uri uri;

  /// The HTTP method.
  final HttpMethod method;

  /// The headers to send.
  final Headers headers;

  /// The body to send.
  final RequestBody body;

  /// The time limits.
  final Timeouts timeouts;

  /// The base wire that sends the request.
  final Wire wire;

  /// The functions that wrap [wire], in the sequence in which they were
  /// added.
  final List<WireDecorator> decorators;

  /// The token that cancels the request, or `null`.
  final CancelToken? cancelToken;

  /// The URI of the first request, if this request follows a redirect.
  /// Otherwise `null`.
  ///
  /// `AutoRedirectingWire` sets this value. A wire that adds credentials
  /// uses it to find a redirect to a different origin. For example,
  /// `TokenAuthWire` does not add its token to such a request.
  final Uri? redirectedFrom;

  /// The values that this request carries to its wires.
  ///
  /// The transport does not send them. For example, `VerboseWire` reads
  /// `logMode` to skip the log of one request.
  final Extras extras;

  /// Whether this request follows a redirect to an origin that is not the
  /// origin of the first request.
  ///
  /// The origin is the scheme, the host, and the port.
  bool get isCrossOriginRedirect {
    final first = redirectedFrom;
    return first != null && !first.hasSameOrigin(uri);
  }

  /// Returns a copy with the given parts replaced.
  ///
  /// The [cancelToken] and [redirectedFrom] arguments are functions that
  /// return the new value. A function can return `null` to remove the value.
  /// If you do not supply it, the copy keeps the current value.
  ///
  /// ```dart
  /// final free = request.copyWith(cancelToken: () => null);
  /// ```
  Request copyWith({
    Uri? uri,
    HttpMethod? method,
    Headers? headers,
    RequestBody? body,
    Timeouts? timeouts,
    Wire? wire,
    List<WireDecorator>? decorators,
    CancelToken? Function()? cancelToken,
    Uri? Function()? redirectedFrom,
    Extras? extras,
  }) => Request(
    uri: uri ?? this.uri,
    method: method ?? this.method,
    headers: headers ?? this.headers,
    body: body ?? this.body,
    timeouts: timeouts ?? this.timeouts,
    wire: wire ?? this.wire,
    decorators: decorators ?? this.decorators,
    cancelToken: cancelToken == null ? this.cancelToken : cancelToken(),
    redirectedFrom: redirectedFrom == null ? this.redirectedFrom : redirectedFrom(),
    extras: extras ?? this.extras,
  );

  /// Returns a copy that also sends through the wire that [decorator] makes.
  ///
  /// Each new wire wraps the wires before it. Thus the last wire that you
  /// add receives the request first.
  Request through(WireDecorator decorator) => copyWith(decorators: [...decorators, decorator]);

  /// Checks that a transport can send this request.
  ///
  /// The URI must be absolute, with the scheme `http` or `https`. A port
  /// must be from 1 to 65535. Each limit of [timeouts] must be `null` or
  /// more than zero. The method and each header name must be an
  /// HTTP token. A header value can contain
  /// only visible ASCII characters, spaces, and tabs. Encode other text, for
  /// example with `Uri.encodeComponent`. Returns this request, or an
  /// [InvalidRequestFailure]. A transport calls this method before it sends
  /// the request. Thus a wrong request does not become a retryable failure.
  Result<Request> validate() {
    final scheme = uri.scheme.toLowerCase();
    if (!uri.hasScheme || uri.host.isEmpty || (scheme != 'http' && scheme != 'https')) {
      return Err(InvalidRequestFailure('The URI "$uri" is not an absolute HTTP or HTTPS address.'));
    }
    if (uri.port < 1 || uri.port > 65535) {
      return Err(InvalidRequestFailure('The port ${uri.port} of the URI "$uri" is not from 1 to 65535.'));
    }
    if (!_token.hasMatch(method.value)) {
      return Err(InvalidRequestFailure('The method "${method.value}" is not valid.'));
    }
    for (final (name, limit) in [
      ('connect', timeouts.connect),
      ('socket', timeouts.socket),
      ('request', timeouts.request),
    ]) {
      if (limit != null && limit <= Duration.zero) {
        return Err(InvalidRequestFailure('The $name time limit $limit is not more than zero. Use null for no limit.'));
      }
    }
    for (final MapEntry(:key, :value) in headers.entries) {
      if (!_token.hasMatch(key)) {
        return Err(InvalidRequestFailure('The header name "$key" is not valid.'));
      }
      if (!_value.hasMatch(value)) {
        return Err(
          InvalidRequestFailure(
            'The value of the header "$key" has a character that is not visible ASCII, a space, or a tab.',
          ),
        );
      }
    }
    return Ok(this);
  }

  static final RegExp _token = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
  static final RegExp _value = RegExp(r'^[\t\x20-\x7E]*$');

  /// Sends the request through all wires.
  ///
  /// Returns the response or a failure. This method does not throw. If a
  /// wire throws, this method returns an [UnexpectedFailure].
  Future<Result<Response>> fetch() async {
    try {
      return await _chain().send(this);
    } on Object catch (error) {
      return Err(UnexpectedFailure('A wire threw an error.', cause: error));
    }
  }

  /// Sends the request through all wires, and returns the reply when its
  /// headers arrive.
  ///
  /// The body of the reply is a stream. Read it fully, or discard it, to
  /// release the connection. A wire that does not implement [StreamWire],
  /// for example a caching wire, reads the full body first. This method
  /// does not throw.
  Future<Result<StreamedResponse>> stream() async {
    try {
      return await _chain().streamOrSend(this);
    } on Object catch (error) {
      return Err(UnexpectedFailure('A wire threw an error.', cause: error));
    }
  }

  /// Each wire is in a probe. A probe records a span in the [Trace] of the
  /// request, if the request has one. Otherwise it calls the wire at once.
  Wire _chain() {
    var chain = probe(wire);
    for (final decorator in decorators) {
      chain = probe(decorator(chain));
    }
    return chain;
  }
}
