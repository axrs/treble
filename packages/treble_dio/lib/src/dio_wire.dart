import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:treble/treble.dart';
import 'package:treble/wires.dart' show HttpsOnlyWire;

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
/// your client apply to each request.
///
/// The wire gives each response as an [Ok], also for a status of 400 or
/// more. Use a status check, for example `assertStatus`, to make a failure.
///
/// The cancel token and the limits of [Timeouts] cancel the Dio request:
///
/// - [Timeouts.connect] sets the Dio `connectTimeout` of each request. The
///   time includes the wait for a free connection of the pool.
/// - [Timeouts.request] applies to the full request, also to the body.
///
/// A limit that is `null` keeps the limit of the `BaseOptions` of the client.
final class DioWire implements Wire {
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
  /// `Timeouts.request` includes all redirects. Each redirect of
  /// `AutoRedirectingWire` starts a new limit.
  ///
  /// The client also follows a redirect from `https` to `http`, which
  /// `HttpsOnlyWire` and `PinnedWire` cannot see. Thus inside these wires
  /// (see [HttpsOnlyWire.isActive]), a wire with this option gives an
  /// [InvalidRequestFailure] and sends nothing.
  final bool followRedirects;

  /// The maximum number of redirects that the client follows.
  final int maxRedirects;

  @override
  Future<Result<Response>> send(Request request) async {
    final token = request.cancelToken;
    if (token?.isCancelled ?? false) return const Err(CancelledFailure());
    if (request.validate() case Err(:final failure)) return Err(failure);
    if (followRedirects && HttpsOnlyWire.isActive) return const Err(_redirectsRefused);
    final EncodedBody body;
    switch (request.body.encode()) {
      case Ok(:final value):
        body = value;
      case Err(:final failure):
        return Err(failure);
    }

    final cancel = dio.CancelToken();
    _Signal? signal;
    var finished = false;
    void fire(_Signal source) {
      if (finished || signal != null) return;
      signal = source;
      cancel.cancel(source.name);
    }

    final limits = request.timeouts;
    final total = limits.request;
    final timer = total == null ? null : Timer(total, () => fire(_Signal.request));
    final stopListening = token?.onCancel(() => fire(_Signal.cancel));
    final active = client ?? dio.Dio();
    try {
      final reply = await active.requestUri<List<int>>(
        request.uri,
        data: _data(body),
        cancelToken: cancel,
        options: dio.Options(
          method: request.method.value,
          headers: _headers(request.headers, body),
          responseType: dio.ResponseType.bytes,
          validateStatus: (_) => true,
          followRedirects: followRedirects,
          maxRedirects: maxRedirects,
          connectTimeout: limits.connect,
        ),
      );
      return Ok(
        DefaultResponse(
          status: reply.statusCode ?? 0,
          reason: reply.statusMessage ?? '',
          headers: Headers.of(reply.headers.map),
          bytes: reply.data ?? const [],
        ),
      );
    } on Object catch (error) {
      return Err(_failure(error, signal));
    } finally {
      finished = true;
      timer?.cancel();
      stopListening?.call();
      if (client == null) active.close(force: true);
    }
  }
}

/// Returns the Dio data for [body], or `null` for an empty body.
Object? _data(EncodedBody body) {
  final stream = body.stream;
  if (stream != null) return stream;
  final bytes = body.bytes;
  if (bytes == null || bytes.isEmpty) return null;
  return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
}

/// Returns the Dio headers for [headers] and [body].
///
/// This function joins the values of one name with a comma. It joins
/// `Cookie` values with a semicolon. A `Content-Type` header of the request
/// replaces the content type of the body.
Map<String, Object> _headers(Headers headers, EncodedBody body) {
  final map = <String, Object>{
    for (final MapEntry(:key, :value) in headers.toMap().entries) key: value.join(key == 'cookie' ? '; ' : ', '),
  };
  final type = body.contentType;
  if (type != null && !map.containsKey('content-type')) map['content-type'] = type;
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

enum _Signal { cancel, request }

HttpFailure _failure(Object error, _Signal? signal) => switch (error) {
  dio.DioException(type: dio.DioExceptionType.cancel) => switch (signal) {
    _Signal.request => const TimeoutFailure('The request time was too long.'),
    _Signal.cancel || null => const CancelledFailure(),
  },
  dio.DioException(
    type: dio.DioExceptionType.connectionTimeout ||
        dio.DioExceptionType.sendTimeout ||
        dio.DioExceptionType.receiveTimeout,
  ) =>
    TimeoutFailure(error.message ?? 'The request time was too long.', cause: error),
  dio.DioException(:final message) => ConnectionFailure(message ?? '${error.error ?? error}', cause: error),
  _ => ConnectionFailure('$error', cause: error),
};
