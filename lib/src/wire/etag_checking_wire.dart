import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/status.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'caching_wire.dart';
import 'response_store.dart';

/// A [Wire] that checks the `ETag` of a cached response before it uses the
/// response.
///
/// Use this wire with a [CachingWire]. A [CachingWire] keeps a response
/// with no time limit. This wire makes sure that the server did not change
/// the resource. For a `GET` request with a response in the [store], the
/// wire does these steps:
///
/// 1. It sends a check request with the [checkMethod], by default `HEAD`.
///    The check request has the URI and the headers of the request, and no
///    body.
/// 2. The wire examines the check reply. If it is a success with the same
///    `ETag`, the wire returns the cached response.
/// 3. Otherwise, the wire removes the cached response and sends the
///    request. Then the [CachingWire] keeps the new response. If the
///    [checkMethod] is `GET`, the check reply is the new response. The wire
///    does not send the request again.
///
/// During the check, the cached response is not in the [store]. Thus the
/// [CachingWire] cannot answer the check request.
///
/// The wire cannot check a cached response with no `ETag` header. Thus it
/// removes that response and sends the request. The check request can fail,
/// for example with no network, or the server can reply with a status of 500
/// or more. Then the wire returns that result and keeps the cached response.
/// The same is true for the request after a check. If the server replies to
/// a `HEAD` check with status 405 or 501, the wire does not send the check
/// to that origin for [recheckAfter]. In that time, it sends only the
/// request. A flush during the check removes the cached response, also if
/// the check shows that it did not change.
///
/// The comparison of two `ETag` values is weak. Thus `W/"1"` and `"1"` are
/// equal.
///
/// Use [ETagCheckingWire.cached] to add a [CachingWire] and this wire in the
/// correct sequence:
///
/// ```dart
/// final api = Api(base: home, wire: const HttpWire())
///     .through(ETagCheckingWire.cached());
/// ```
///
/// To add the two wires yourself, give them the same [store]. Add this wire
/// after the [CachingWire], with no wire between them. Then this wire
/// receives each request first, and it uses the same store key as the
/// [CachingWire].
///
/// This wire differs from `ETagCachingWire`. That wire sends a conditional
/// `GET` request with `If-None-Match`, and it needs a server that replies
/// with status 304. This wire needs only a server that gives the `ETag` of
/// a resource.
///
/// The key contains only the headers that the request has when it gets to
/// this wire. Add each wire that adds credentials, for example a
/// `TokenAuthWire`, after this wire. If this wire wraps the token wire, the
/// key has no token, and different users get the same response.
final class ETagCheckingWire implements NamedWire {
  /// Creates a wire that sends through [origin] and checks the responses
  /// in [store].
  const ETagCheckingWire(
    this.origin, {
    required this.store,
    this.checkMethod = HttpMethod.head,
    this.recheckAfter = const Duration(minutes: 10),
  });

  /// Returns a [WireDecorator] that makes an [ETagCheckingWire] for [store].
  ///
  /// Use it after a [CachingWire] with the same [store].
  static WireDecorator decorator({
    required ResponseStore store,
    HttpMethod checkMethod = HttpMethod.head,
    Duration recheckAfter = const Duration(minutes: 10),
  }) =>
      (origin) => ETagCheckingWire(origin, store: store, checkMethod: checkMethod, recheckAfter: recheckAfter);

  /// Returns a [WireDecorator] that makes a [CachingWire] and an
  /// [ETagCheckingWire] that share one store.
  ///
  /// If [store] is `null`, this method creates one [MemoryResponseStore].
  /// All wires that the decorator makes use that store. The [flush] pattern
  /// goes to the [CachingWire].
  static WireDecorator cached({
    ResponseStore? store,
    Pattern? flush,
    HttpMethod checkMethod = HttpMethod.head,
    Duration recheckAfter = const Duration(minutes: 10),
  }) {
    final shared = store ?? MemoryResponseStore();
    return (origin) => ETagCheckingWire(
      CachingWire(origin, flush: flush, store: shared),
      store: shared,
      checkMethod: checkMethod,
      recheckAfter: recheckAfter,
    );
  }

  /// The wire that receives the requests, usually a [CachingWire].
  final Wire origin;

  /// The store of the [CachingWire] that this wire checks.
  final ResponseStore store;

  /// The method of the check request. The default is `HEAD`.
  final HttpMethod checkMethod;

  /// The time after which the wire tries the check again for an origin
  /// that refused the [checkMethod] with status 405 or 501.
  ///
  /// The server can change. Thus the wire does not stop the checks for all
  /// time. The default is 10 minutes.
  final Duration recheckAfter;

  @override
  String get name => 'ETagCheckingWire';

  @override
  Future<Result<Response>> send(Request request) async {
    if (request.method != HttpMethod.get) return origin.send(request);
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    final key = storeKey(request);
    final cached = store.read(key);
    if (cached == null) return origin.send(request);
    final version = cached.headers.first('ETag');
    if (version == null) {
      store.remove(key);
      return origin.send(request);
    }
    // Remove the cached response during the check. Thus a cache in origin
    // cannot answer the check, also if the check method is GET.
    store.remove(key);
    // A flush during the request makes the cached response old. Then do not
    // put it back.
    final flushes = flushCount(store);
    void restore() {
      if (flushes == flushCount(store)) store.write(key, cached);
    }

    final refused = _noCheck[store] ??= <String, DateTime>{};
    final label = '${checkMethod.value} ${_origin(request.uri)}';
    final since = refused[label];
    if (since != null && DateTime.now().difference(since) >= recheckAfter) refused.remove(label);
    if (!refused.containsKey(label)) {
      final check = await origin.send(request.copyWith(method: checkMethod, body: const EmptyBody()));
      switch (check) {
        case Err():
          // The check failed, for example with no network. Keep the cached
          // response. The next request checks it again.
          restore();
          return check;
        case Ok(:final value) when value.isSuccess && _same(value.headers.first('ETag'), version):
          // The server has the same version. A flush during the check
          // still removes the response from the store.
          restore();
          return Ok(cached);
        case Ok(:final value) when checkMethod != HttpMethod.get && (value.status == 405 || value.status == 501):
          // The server does not know the check method. Do not try it again
          // for this origin for some time. Send only the request.
          refused[label] = DateTime.now();
        case Ok(:final value) when value.status >= 500:
          // A 5xx reply is a failure of the server. It does not show that
          // the resource changed. Keep the cached response, as for a
          // failure.
          restore();
          return check;
        case Ok() when checkMethod == HttpMethod.get:
          // The check was the full request. Do not send it again.
          return check;
        case Ok():
          break;
      }
    }
    final result = await origin.send(request);
    // Keep the old response if the new request fails. The next request
    // checks it again.
    if (_failed(result) && store.read(key) == null) restore();
    return result;
  }

  /// Whether [result] is a failure or a reply with a status of 500 or more.
  ///
  /// Neither shows that the resource changed.
  static bool _failed(Result<Response> result) => switch (result) {
    Err() => true,
    Ok(:final value) => value.status >= 500,
  };

  /// The origins whose server refused the check method, with the time of
  /// the refusal, for each store.
  ///
  /// A wire is new for each request. Thus the wires that share a store keep
  /// this record together.
  static final Expando<Map<String, DateTime>> _noCheck = Expando('ETagCheckingWire');

  static String _origin(Uri uri) => '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';

  /// Whether [actual] and [expected] are equal in a weak comparison.
  static bool _same(String? actual, String expected) => actual != null && _weak(actual) == _weak(expected);

  static String _weak(String tag) {
    final trimmed = tag.trim();
    return trimmed.startsWith('W/') ? trimmed.substring(2) : trimmed;
  }
}
