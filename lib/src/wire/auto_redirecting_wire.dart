import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/uri_ext.dart';
import '../core/wire.dart';

/// A [Wire] that follows the redirects of a server.
///
/// A redirect is a response with one `Location` header and a status in
/// [redirectStatuses]. The wire does not follow a different 3xx status, for
/// example 304 (not modified). It also does not follow a reply with more
/// than one `Location` header, because the target is not clear. `DioWire`
/// and `MkWire` give each `Location` value apart. The `IOClient` of
/// `package:http`, which `HttpWire` uses on `dart:io`, joins the lines of
/// one header into one value. Thus with `HttpWire` the wire can see one
/// `Location` value that contains the two addresses. For a redirect, the
/// wire sends the request again to that location. The wire keeps the method,
/// the headers, and the body, with these exceptions:
///
/// - A 303 reply changes the method to `GET` and removes the body, with
///   its `Content-Type`, `Content-Length`, and `Content-Encoding` headers.
/// - A 301 or 302 reply to a `POST` request does the same.
/// - A redirect to a different origin (scheme, host, or port) removes the
///   headers in [credentialHeaders] and in [extraCredentialHeaders]. Thus a
///   token does not go to a different server. [credentialHeaders] also
///   contains the headers that many APIs use for keys, for example
///   `X-Api-Key`.
///
/// Each redirected request has [Request.redirectedFrom]. `TokenAuthWire`
/// uses it, and does not add its token to a request for a different
/// origin. Thus you can add `TokenAuthWire` before or after this wire. For
/// a token in a header that is not in [credentialHeaders], add the name to
/// [extraCredentialHeaders]. You can also add `TokenAuthWire` before this
/// wire. Then this wire wraps the token wire, and the token wire sees each
/// redirect.
///
/// The redirected request does not have the fragment of the `Location`, the
/// text after `#`, because a client does not send a fragment.
///
/// The wire reads a `Location` with `http` or `https` and no host as a
/// browser does. Thus `https:login` from an `https` request is relative,
/// and `http:example.com` goes to `http://example.com`.
///
/// The wire does not follow a redirect to an address that is not `http` or
/// `https`, for example `myapp://callback?code=1`. It returns that reply, so
/// that the caller can read its `Location` header.
///
/// The wire also does not follow a `Location` that a transport cannot send.
/// Examples are `//` with no host, and a port that is not from 1 to 65535.
/// The wire returns that reply, and does not give an
/// [InvalidRequestFailure]. See [Request.validate] for the rules.
///
/// The wire also does not follow a redirect from `https` to `http`, and
/// returns that reply. Without TLS, a person in the middle of the connection
/// can read and change the next request and its body. Set
/// [allowDowngrade] to follow such a redirect. To refuse each request
/// without TLS, also the first one, add an `HttpsOnlyWire` inside this wire.
///
/// The wire does not follow a redirect that must send again a body that is
/// not repeatable (see [RequestBody.repeatable]). It stops if the caller
/// cancels the request.
final class AutoRedirectingWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] and follows a maximum of
  /// [maxRedirects] redirects.
  ///
  /// A redirect to a different origin also removes each header in
  /// [extraCredentialHeaders].
  const AutoRedirectingWire(
    this.origin, {
    this.maxRedirects = 5,
    this.allowDowngrade = false,
    this.extraCredentialHeaders = const {},
  });

  /// Returns a [WireDecorator] that makes an [AutoRedirectingWire] with
  /// these options.
  ///
  /// ```dart
  /// request.through(AutoRedirectingWire.decorator(maxRedirects: 3));
  /// ```
  static WireDecorator decorator({
    int maxRedirects = 5,
    bool allowDowngrade = false,
    Set<String> extraCredentialHeaders = const {},
  }) =>
      (origin) => AutoRedirectingWire(
        origin,
        maxRedirects: maxRedirects,
        allowDowngrade: allowDowngrade,
        extraCredentialHeaders: extraCredentialHeaders,
      );

  /// The wire that gets each request.
  final Wire origin;

  /// The maximum number of redirects to follow.
  final int maxRedirects;

  /// Whether the wire follows a redirect from `https` to `http`.
  ///
  /// The default is `false`.
  final bool allowDowngrade;

  /// The names of the other headers that a redirect to a different origin
  /// removes.
  ///
  /// The wire also removes each header in [credentialHeaders]. Add each
  /// header of your API that contains a secret and that is not in
  /// [credentialHeaders]. The comparison of names ignores letter case.
  final Set<String> extraCredentialHeaders;

  @override
  String get name => 'AutoRedirectingWire';

  @override
  Future<Result<Response>> send(Request request) => _follow(request, origin.send, (response) => response, (_) async {});

  /// Sends the request, and follows redirects in the same conditions as
  /// [send]. Before it follows a redirect, the wire discards the body.
  @override
  Future<Result<StreamedResponse>> stream(Request request) =>
      _follow(request, origin.streamOrSend, (reply) => reply.head, (reply) => reply.discard());

  Future<Result<T>> _follow<T>(
    Request request,
    Future<Result<T>> Function(Request request) call,
    Response Function(T value) head,
    Future<void> Function(T value) release,
  ) async {
    var current = request;
    var result = await call(current);
    for (var hop = 0; hop < maxRedirects; hop++) {
      final value = result.valueOrNull;
      if (value == null) break;
      final response = head(value);
      if (!redirectStatuses.contains(response.status)) break;
      final locations = response.headers.values('Location');
      final joined = locations.length == 1 ? _resolve(current.uri, locations.single.trim()) : null;
      if (joined == null) break;
      // A fragment is for the client, not the server. Do not send it.
      final resolved = joined.hasFragment ? joined.removeFragment() : joined;
      // A redirect to a different scheme, for example the scheme of an app
      // (`myapp://callback?code=1`), is for the caller. Give it the reply.
      final scheme = resolved.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') break;
      // A redirect from `https` to `http` removes TLS. Give the reply to the
      // caller, unless the caller accepts the downgrade.
      if (!allowDowngrade && scheme == 'http' && current.uri.scheme.toLowerCase() == 'https') break;
      final next = _next(current, resolved, response.status);
      // A transport refuses a request that is not valid. Give the reply to
      // the caller in place of that failure.
      if (next.validate().isErr) break;
      if (identical(next.body, current.body) && !current.body.repeatable) break;
      await release(value);
      if (current.cancelToken?.isCancelled ?? false) {
        return const Err(CancelledFailure());
      }
      current = next;
      result = await call(current);
    }
    return result;
  }

  /// Returns the address of [location] from the request to [base], or
  /// `null` if [location] is not a valid reference.
  ///
  /// A `Location` with the scheme `http` or `https` and no host, for example
  /// `https:login`, is not a full address. The wire reads it as a browser
  /// does (see the WHATWG URL standard):
  ///
  /// - With the scheme of [base], it is relative. Thus `https:login` from
  ///   `https://example.com/a/b` goes to `https://example.com/a/login`.
  ///   With `//` after the colon, the host follows.
  /// - With a different scheme, the host follows the colon and the slashes.
  ///   Thus `http:example.com/x` goes to `http://example.com/x`.
  static Uri? _resolve(Uri base, String location) {
    final colon = location.indexOf(':');
    final scheme = colon < 0 ? '' : location.substring(0, colon).toLowerCase();
    if (scheme == 'http' || scheme == 'https') {
      final rest = location.substring(colon + 1);
      final target = Uri.tryParse(location);
      if (target != null && target.host.isEmpty) {
        final same = scheme == base.scheme.toLowerCase();
        if (same && !rest.startsWith('//')) {
          final relative = Uri.tryParse(rest);
          return relative == null ? null : base.resolveUri(relative);
        }
        final authority = rest.replaceFirst(RegExp(r'^[/\\]+'), '');
        return authority.isEmpty ? null : Uri.tryParse('$scheme://$authority');
      }
    }
    final target = Uri.tryParse(location);
    return target == null ? null : base.resolveUri(target);
  }

  /// Returns the request for the redirect with [status] to [target].
  ///
  /// A 303 reply changes the method to `GET`. A 301 or 302 reply to a `POST`
  /// request does the same. Then the request has no body. A redirect
  /// to a different origin removes the headers with credentials.
  Request _next(Request current, Uri target, int status) {
    final first = current.redirectedFrom ?? current.uri;
    var next = current.copyWith(uri: target, redirectedFrom: () => first);
    final method = current.method;
    final toGet =
        (status == 303 && method != HttpMethod.get && method != HttpMethod.head) ||
        ((status == 301 || status == 302) && method == HttpMethod.post);
    if (toGet) {
      next = next.copyWith(
        method: HttpMethod.get,
        body: const EmptyBody(),
        headers: next.headers.reset('Content-Type').reset('Content-Length').reset('Content-Encoding'),
      );
    }
    if (!current.uri.hasSameOrigin(target)) {
      var headers = next.headers;
      for (final name in [...credentialHeaders, ...extraCredentialHeaders]) {
        headers = headers.reset(name);
      }
      next = next.copyWith(headers: headers);
    }
    return next;
  }

  /// The statuses that the wire follows as a redirect.
  static const Set<int> redirectStatuses = {300, 301, 302, 303, 307, 308};

  /// The headers that the wire removes for a redirect to a different origin.
  ///
  /// The list contains the standard credential headers. It also contains
  /// the headers that many APIs use for keys and session tokens. To remove
  /// other headers, use [extraCredentialHeaders].
  static const List<String> credentialHeaders = [
    'Authorization',
    'Proxy-Authorization',
    'Cookie',
    'X-Api-Key',
    'Api-Key',
    'X-Auth-Token',
    'X-Access-Token',
    'X-Refresh-Token',
    'X-Session-Token',
    'X-Csrf-Token',
    'X-Xsrf-Token',
    'X-Goog-Api-Key',
    'X-Amz-Security-Token',
    'Private-Token',
    'X-Vault-Token',
    'Ocp-Apim-Subscription-Key',
    'X-Functions-Key',
  ];
}
