import 'cancel_token.dart';
import 'headers.dart';
import 'http_failure.dart';
import 'http_method.dart';
import 'request_body.dart';
import 'response.dart';
import 'result.dart';
import 'streamed_response.dart';
import 'uri_ext.dart';
import 'wire.dart';

/// The time limits of a request.
final class Timeouts {
  /// Creates time limits. A `null` value means no limit.
  const Timeouts({this.connect, this.read});

  /// The maximum time to open a connection, or `null`.
  ///
  /// A transport applies this limit only if its client supports a limit for
  /// each request. For example, `DioWire` applies it, but `HttpWire` does
  /// not. For `HttpWire`, set the limit on the client.
  final Duration? connect;

  /// The maximum time to receive the full response, or `null`.
  final Duration? read;

  /// Returns a copy with the given limits replaced.
  ///
  /// Each argument is a function that returns the new limit. The function can
  /// return `null` to remove the limit. An argument that you do not supply
  /// keeps the current limit.
  ///
  /// ```dart
  /// final noRead = timeouts.copyWith(read: () => null);
  /// ```
  Timeouts copyWith({Duration? Function()? connect, Duration? Function()? read}) => Timeouts(
    connect: connect == null ? this.connect : connect(),
    read: read == null ? this.read : read(),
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
  );

  /// Returns a copy that also sends through the wire that [decorator] makes.
  ///
  /// Each new wire wraps the wires before it. Thus the last wire that you
  /// add receives the request first.
  Request through(WireDecorator decorator) =>
      copyWith(decorators: [...decorators, decorator]);

  /// Checks that a transport can send this request.
  ///
  /// The URI must be absolute, with the scheme `http` or `https`. A port
  /// must be from 1 to 65535. The method and each header name must be an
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

  Wire _chain() {
    var chain = wire;
    for (final decorator in decorators) {
      chain = decorator(chain);
    }
    return chain;
  }
}
