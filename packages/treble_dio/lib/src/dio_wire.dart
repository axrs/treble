import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:treble/treble.dart';
import 'package:treble/wires.dart' show HttpsOnlyWire;

import 'idle_limit.dart';

/// A [Wire] that sends requests with a [dio.Dio] client.
///
/// Set this wire as the base wire of a [Request] to use Dio in place of
/// `package:http`. All Treble wires, views, and results work the same.
///
/// ```dart
/// final client = Dio();
/// final result = await Request(
///   uri: Uri.parse('https://example.com'),
///   wire: DioWire(client: client),
/// ).fetch();
/// ```
///
/// If [client] is `null`, the wire creates a client for each request and
/// closes it after it reads the response. If you supply a [client], you own
/// it. The wire does not close it. The interceptors and the base options of
/// your client apply to each request, except a redirect to a different
/// origin (see `Request.isCrossOriginRedirect`).
///
/// The base headers, the base query parameters, and the interceptors of
/// your client can add a credential, for example an `Authorization`
/// header. `AutoRedirectingWire` cannot see or remove it. Thus for a
/// redirect to a different origin, the wire does not use them. It uses only
/// the adapter and the time limits of your client. Thus the pins, the
/// proxy, and the pool of connections stay. Each other interceptor, for
/// example a cookie manager or a log, also does not see that request.
///
/// The wire gives each response as an [Ok], also for a status of 400 or
/// more. Use a status check, for example `assertStatus`, to make a failure.
///
/// The cancel token and the limits of [Timeouts] cancel the Dio request:
///
/// - [Timeouts.connect] sets the Dio `connectTimeout` of each request. The
///   time includes the wait for a free connection of the pool.
/// - [Timeouts.socket] starts when the wire calls Dio. Dio does not show
///   when the connection is open. Thus the time also includes the
///   interceptors of the client, the wait for a free connection of the pool,
///   and the connect time. An interceptor can take a long time, for example
///   one that refreshes a token. For such an interceptor, use a longer
///   limit, or use a `TokenAuthWire` in place of the interceptor. The wire
///   watches each part of the request body that Dio sends, the response
///   headers, and each part of the response body. The wire does not use the
///   Dio `receiveTimeout`, because it also runs while your code pauses the
///   body.
/// - [Timeouts.request] applies to the full request, also to the body.
///
/// A limit that is `null` keeps the limit of the `BaseOptions` of the client.
///
/// Do not send a request through `TrustedWire` with a [client] that other
/// requests share. The client can keep the `HttpClient` that accepts each
/// certificate, and use it for all later requests.
///
/// `PinnedWire` protects a [client] only if the client creates its
/// `HttpClient` in the request. A shared client creates its `HttpClient` in
/// its first request, and keeps it for all later requests. If the first
/// request goes through a `PinnedWire`, all later requests keep its pins,
/// also requests without the wire or with different pins. If it does not,
/// the later requests have no pins. To pin the certificates of a shared
/// client, give it the client of `PinnedWire.httpClient`:
///
/// ```dart
/// final pinned = PinnedWire.httpClient(certificates: [pem]).valueOrNull!;
/// final client = Dio()..httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => pinned);
/// ```
///
/// The wire implements [StreamWire]. Thus `Request.stream` gives the body
/// as the server sends it.
final class DioWire implements NamedWire, StreamWire {
  /// Creates a wire that uses [client].
  const DioWire({this.client, this.followRedirects = false, this.maxRedirects = 5});

  /// The client that sends the requests, or `null`.
  final dio.Dio? client;

  /// Whether the client follows redirects automatically.
  ///
  /// The default is `false`. On a redirect to a different server, the client
  /// of the platform keeps some credential headers. For example, it keeps
  /// `X-Api-Key`. Use `AutoRedirectingWire` in place of this option. That
  /// wire removes the credentials. Also, the token wires see each redirect.
  ///
  /// The wire does not see a redirect that the client follows. Thus
  /// `Timeouts.socket` and `Timeouts.request` include all redirects, also if
  /// the server replies at once each time. Each redirect of
  /// `AutoRedirectingWire` starts new limits.
  ///
  /// The client also follows a redirect from `https` to `http`, which
  /// `HttpsOnlyWire` and `PinnedWire` cannot see. Thus inside these wires
  /// (see [HttpsOnlyWire.isActive]), a wire with this option gives an
  /// [InvalidRequestFailure] and sends nothing.
  final bool followRedirects;

  /// The maximum number of redirects that the client follows.
  final int maxRedirects;

  @override
  String get name => 'DioWire';

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    final token = request.cancelToken;
    if (token?.isCancelled ?? false) return const Err(CancelledFailure());
    if (request.validate() case Err(:final failure)) return Err(failure);
    if (followRedirects && HttpsOnlyWire.isActive) return const Err(_redirectsRefused);
    final uri = request.uri;
    final EncodedBody body;
    switch (request.body.encode()) {
      case Ok(:final value):
        body = value;
      case Err(:final failure):
        return Err(failure);
    }

    final cancel = dio.CancelToken();
    final abort = Completer<void>();
    _Signal? signal;
    var finished = false;
    void fire(_Signal source) {
      if (finished || signal != null) return;
      signal = source;
      cancel.cancel(source.name);
      abort.complete();
    }

    final limits = request.timeouts;
    final total = limits.request;
    final timer = total == null ? null : Timer(total, () => fire(_Signal.request));
    final quiet = limits.socket;
    final idle = quiet == null ? null : IdleLimit(quiet, () => fire(_Signal.socket));
    // A reply can arrive before Dio sends all of the body. After the reply,
    // only the reads of your code start the idle time again.
    var replied = false;
    void progress() {
      if (!replied) idle?.touch();
    }

    final stopListening = token?.onCancel(() => fire(_Signal.cancel));
    final shared = client;
    final active = shared == null
        ? dio.Dio()
        : request.isCrossOriginRedirect
        ? _foreign(shared)
        : shared;
    void cleanup() {
      if (finished) return;
      finished = true;
      timer?.cancel();
      idle?.stop();
      stopListening?.call();
      if (client == null) active.close(force: true);
    }

    var handedOff = false;
    try {
      // Dio does not show when the connection is open. Thus the idle time
      // starts now.
      idle?.touch();
      final reply = await active.requestUri<dio.ResponseBody>(
        uri,
        data: _data(body, idle == null ? null : progress),
        cancelToken: cancel,
        onSendProgress: idle == null ? null : (_, _) => progress(),
        options: dio.Options(
          method: request.method.value,
          headers: _headers(request.headers, body),
          responseType: dio.ResponseType.stream,
          validateStatus: (_) => true,
          followRedirects: followRedirects,
          maxRedirects: maxRedirects,
          connectTimeout: limits.connect,
        ),
      );
      // The idle time of the body starts when your code reads it.
      replied = true;
      idle?.stop();
      final source = reply.data?.stream ?? const Stream<List<int>>.empty();
      final headers = _received(reply.headers.map);
      final status = reply.statusCode ?? 0;
      final length = StreamedResponse.bodyLength(
        announced: int.tryParse(reply.headers.value('content-length') ?? ''),
        method: request.method.value,
        status: status,
        headers: headers,
      );
      handedOff = true;
      return Ok(
        StreamedResponse(
          status: status,
          reason: reply.statusMessage ?? '',
          headers: headers,
          length: length,
          body: _guard(source, abort.future, () => signal, cleanup, idle),
        ),
      );
    } on Object catch (error) {
      return Err(_failure(error, signal));
    } finally {
      if (!handedOff) cleanup();
    }
  }
}

/// Returns a stream of the bytes of [source] that obeys the abort.
///
/// The stream changes each error into an [HttpFailure]. If [abort]
/// completes, the stream gives a failure and closes. The function calls
/// [cleanup] one time, when the stream closes or the listener cancels it.
/// The [idle] time runs only while the listener waits for a part.
Stream<List<int>> _guard(
  Stream<List<int>> source,
  Future<void> abort,
  _Signal? Function() signal,
  void Function() cleanup,
  IdleLimit? idle,
) {
  StreamSubscription<List<int>>? subscription;
  var closed = false;
  var waiting = false;
  late final StreamController<List<int>> out;
  void finish([HttpFailure? failure]) {
    // The source is at its end, it has a failure, or it was cancelled. Do not
    // cancel it again in `onCancel`. A subscription at its end gives a
    // completed future of the root zone. A test zone, for example the zone of
    // `fakeAsync`, does not run the callbacks of that future.
    subscription = null;
    if (closed) return;
    closed = true;
    if (failure != null) out.addError(failure);
    unawaited(out.close());
    cleanup();
  }

  out = StreamController<List<int>>(
    onListen: () {
      if (closed) return;
      waiting = true;
      idle?.touch();
      subscription = source.listen(
        (part) {
          if (waiting) idle?.touch();
          out.add(part);
        },
        onError: (Object error) => finish(_failure(error, signal())),
        onDone: finish,
        cancelOnError: true,
      );
    },
    onPause: () {
      waiting = false;
      idle?.stop();
      subscription?.pause();
    },
    onResume: () {
      waiting = true;
      idle?.touch();
      subscription?.resume();
    },
    onCancel: () {
      if (!closed) {
        closed = true;
        cleanup();
      }
      return subscription?.cancel();
    },
  );
  unawaited(
    abort.then((_) {
      if (closed) return;
      final active = subscription;
      finish(_aborted(signal()));
      unawaited(active?.cancel());
    }),
  );
  return out.stream;
}

/// Returns a client for a redirect to a different origin, with no part of
/// [client] that can add a credential.
///
/// The base headers, the base query parameters, and the interceptors of
/// [client] can add a token. `AutoRedirectingWire` cannot see them, and
/// cannot remove them. Thus the new client does not have them. It uses the
/// adapter of [client], so that the pins, the proxy, and the pool of
/// connections stay. It also keeps the time limits of [client]. The wire
/// must not close the new client, because that closes the shared adapter.
dio.Dio _foreign(dio.Dio client) {
  final base = client.options;
  return dio.Dio(
      dio.BaseOptions(
        connectTimeout: base.connectTimeout,
        sendTimeout: base.sendTimeout,
        receiveTimeout: base.receiveTimeout,
        persistentConnection: base.persistentConnection,
      ),
    )
    ..httpClientAdapter = client.httpClientAdapter
    ..transformer = client.transformer;
}

/// Returns the response headers of [map], as the other transports give them.
///
/// Dio gives a list of values for a header that the server sends on more
/// than one line. This function joins the values of one name with `, `, as
/// `MkWire` does. Thus `Headers.first` gives all values. It keeps each
/// `Set-Cookie` value apart, because a cookie can contain a comma. It also
/// keeps each `Location` value apart, so that `AutoRedirectingWire` can
/// refuse a reply with more than one location.
Headers _received(Map<String, List<String>> map) => Headers.of({
  for (final MapEntry(:key, :value) in map.entries)
    key: const {'set-cookie', 'location'}.contains(key.toLowerCase()) ? value : value.join(', '),
});

/// Returns the Dio data for [body], or `null` for an empty body.
///
/// If [progress] is not `null`, a stream calls it at each part that Dio
/// takes. For bytes, the `onSendProgress` of Dio shows the progress.
Object? _data(EncodedBody body, void Function()? progress) {
  final stream = body.stream;
  if (stream != null) return progress == null ? stream : watchStream(stream, progress);
  final bytes = body.bytes;
  if (bytes == null || bytes.isEmpty) return null;
  return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
}

/// Returns the Dio headers for [headers] and [body].
///
/// This function joins the values of one name with a comma. It joins
/// `Cookie` values with a semicolon. A `Content-Type` header of the request
/// replaces the content type of the body, except in the cases of
/// [EncodedBody.contentTypeFor].
Map<String, Object> _headers(Headers headers, EncodedBody body) {
  final map = <String, Object>{
    for (final MapEntry(:key, :value) in headers.toMap().entries) key: value.join(key == 'cookie' ? '; ' : ', '),
  };
  final type = body.contentTypeFor(map['content-type'] as String?);
  if (type != null) map['content-type'] = type;
  final encoding = body.contentEncoding;
  if (encoding != null && !map.containsKey('content-encoding')) map['content-encoding'] = encoding;
  final length = body.length;
  if (body.stream != null && length != null) map['content-length'] = '$length';
  return map;
}

/// The failure of a wire with `followRedirects: true` inside an
/// `HttpsOnlyWire` or a `PinnedWire`.
const InvalidRequestFailure _redirectsRefused = InvalidRequestFailure(
  'The client cannot follow redirects by itself inside HttpsOnlyWire or PinnedWire, because these wires cannot '
  'check a redirect from https to http. Use AutoRedirectingWire in place of followRedirects.',
);

enum _Signal { cancel, request, socket }

HttpFailure _aborted(_Signal? signal) => switch (signal) {
  _Signal.request => const TimeoutFailure('The request time was too long.'),
  _Signal.socket => const TimeoutFailure('The connection had no data for too long.'),
  _Signal.cancel || null => const CancelledFailure(),
};

HttpFailure _failure(Object error, _Signal? signal) => switch (error) {
  dio.DioException(type: dio.DioExceptionType.cancel) => _aborted(signal),
  dio.DioException(
    type: dio.DioExceptionType.connectionTimeout ||
        dio.DioExceptionType.sendTimeout ||
        dio.DioExceptionType.receiveTimeout,
  ) =>
    TimeoutFailure(error.message ?? 'The request time was too long.', cause: error),
  dio.DioException(:final message) => ConnectionFailure(message ?? '${error.error ?? error}', cause: error),
  _ => ConnectionFailure('$error', cause: error),
};
