import 'dart:async';

import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that adds an access token to each request.
///
/// The wire gets the token from [token] and sends it in the [header], after
/// the [scheme]. The default header is `Authorization: Bearer <token>`. The
/// wire does not change a request that already has the [header]. The wire
/// also does not change a redirect to a different origin (see
/// [Request.isCrossOriginRedirect]). Thus the token does not go to a
/// different server.
///
/// Add this wire after each caching wire, for example `CachingWire` or
/// `FcWire`. A caching wire makes its key from the headers that the request
/// has when it gets to the caching wire. If the caching wire wraps this
/// wire, the key has no token, and different users get the same response.
///
/// The [refresh] function is optional. If you supply it, the wire handles a
/// reply with status 401. It gets a new token from [refresh] and sends the
/// request again, one time. It does not send again a body that is not
/// repeatable. If [token] or [refresh] gives a failure, the wire returns
/// that failure.
///
/// Use a `TokenCache` to share one token between all requests:
///
/// ```dart
/// final tokens = TokenCache(fetch: () => auth.login());
/// final api = Api(base: home, wire: const HttpWire())
///     .through(TokenAuthWire.decorator(token: tokens.token, refresh: tokens.refresh));
/// ```
///
/// For an API key in a different header, set [header] and set [scheme] to
/// an empty text:
///
/// ```dart
/// TokenAuthWire.decorator(token: () => Ok(key), header: 'X-Api-Key', scheme: '');
/// ```
final class TokenAuthWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] with the token from [token].
  const TokenAuthWire(
    this.origin, {
    required this.token,
    this.refresh,
    this.header = 'Authorization',
    this.scheme = 'Bearer',
  });

  /// Returns a [WireDecorator] that makes a [TokenAuthWire] with these
  /// options.
  static WireDecorator decorator({
    required FutureOr<Result<String>> Function() token,
    FutureOr<Result<String>> Function(String stale)? refresh,
    String header = 'Authorization',
    String scheme = 'Bearer',
  }) =>
      (origin) => TokenAuthWire(origin, token: token, refresh: refresh, header: header, scheme: scheme);

  /// The wire that receives the changed request.
  final Wire origin;

  /// The function that gives the token for a request.
  final FutureOr<Result<String>> Function() token;

  /// The function that gives a new token after a reply with status 401, or
  /// `null`.
  ///
  /// The wire gives it the token that the server refused.
  final FutureOr<Result<String>> Function(String stale)? refresh;

  /// The name of the header that has the token.
  final String header;

  /// The text before the token in the header, for example `Bearer`.
  ///
  /// If it is empty, the header has only the token.
  final String scheme;

  @override
  String get name => 'TokenAuthWire';

  @override
  Future<Result<Response>> send(Request request) => _send(request, origin.send, (response) => response, (_) async {});

  /// Sends the request with the token, in the same conditions as [send].
  ///
  /// Before it sends the request again after a 401, the wire discards the
  /// body of the reply.
  @override
  Future<Result<StreamedResponse>> stream(Request request) =>
      _send(request, origin.streamOrSend, (reply) => reply.head, (reply) => reply.discard());

  Future<Result<T>> _send<T>(
    Request request,
    Future<Result<T>> Function(Request request) call,
    Response Function(T value) head,
    Future<void> Function(T value) release,
  ) async {
    if (request.headers.contains(header) || request.isCrossOriginRedirect) return call(request);
    final String first;
    switch (await token()) {
      case Ok(:final value):
        first = value;
      case Err(:final failure):
        return Err(failure);
    }
    final result = await call(_with(request, first));
    final refresh = this.refresh;
    final refused = result.valueOrNull;
    if (refresh == null || refused == null || head(refused).status != 401 || !request.body.repeatable) {
      return result;
    }
    await release(refused);
    return switch (await refresh(first)) {
      Ok(:final value) => call(_with(request, value)),
      Err(:final failure) => Err(failure),
    };
  }

  Request _with(Request request, String value) =>
      request.copyWith(headers: request.headers.add(header, scheme.isEmpty ? value : '$scheme $value'));
}
