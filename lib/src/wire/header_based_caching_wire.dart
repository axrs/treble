import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'response_store.dart';

/// A [Wire] that keeps responses and asks the server if they changed.
///
/// The wire keeps the response of a `GET` request that has the
/// [versionHeader]. For the next equal request, the wire sends the kept
/// version in the [conditionHeader]. If the server replies with status 304,
/// the wire returns the kept response. The headers of the 304 reply, for
/// example a new `Cache-Control`, replace the kept headers of the same name.
///
/// The wire does not keep a response with `Cache-Control: no-store`, and
/// removes the kept version for it. The kept response has no `Set-Cookie`
/// header, so that a cookie of one caller does not go to the later
/// callers. The caller of the request gets the full response.
///
/// A request makes a new wire for each `fetch`. Supply a [store] to keep the
/// responses between calls.
///
/// The key contains only the headers that the request has when it gets to
/// this wire. Add each wire that adds credentials, for example a
/// `TokenAuthWire`, after this wire. If this wire wraps the token wire, the
/// key has no token, and different users get the same response.
abstract base class HeaderBasedCachingWire implements NamedWire {
  /// Creates a wire that sends through [origin].
  ///
  /// If [store] is `null`, the wire creates its own [MemoryResponseStore].
  HeaderBasedCachingWire(
    this.origin, {
    required this.versionHeader,
    required this.conditionHeader,
    ResponseStore? store,
  }) : store = store ?? MemoryResponseStore();

  /// The wire that receives the requests.
  final Wire origin;

  /// The response header that identifies the version of the content.
  final String versionHeader;

  /// The request header that asks if the content changed.
  final String conditionHeader;

  /// The store of the kept responses.
  final ResponseStore store;

  /// The name of the wire in a trace. A subclass can replace it.
  @override
  String get name => '$runtimeType';

  @override
  Future<Result<Response>> send(Request request) async {
    if (request.method != HttpMethod.get || request.headers.contains(conditionHeader)) {
      return origin.send(request);
    }
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    final key = storeKey(request);
    final cached = store.read(key);
    final version = cached?.headers.first(versionHeader);
    final result = await origin.send(
      version == null
          ? request
          : request.copyWith(
              headers: request.headers.set(conditionHeader, version),
            ),
    );
    if (result case Ok(:final value)) {
      if (cached != null && value.status == 304) {
        final updated = _update(cached, value.headers);
        // The 304 reply can say that the response must not stay.
        if (isNoStore(updated.headers)) {
          store.remove(key);
        } else {
          store.write(key, storable(updated));
        }
        return Ok(updated);
      }
      if (isCacheable(value) && value.headers.contains(versionHeader)) {
        store.write(key, storable(value));
      } else if (value.status >= 200 && value.status < 300) {
        // A new version that the wire cannot keep, for example with
        // `Cache-Control: no-store`, makes the kept version old.
        store.remove(key);
      }
    }
    return result;
  }

  /// Returns [cached] with each header of the 304 reply in place of the
  /// header of the same name, as RFC 9111 specifies. The headers that
  /// describe the body of the 304 reply do not change [cached].
  static Response _update(Response cached, Headers fresh) {
    final names = {
      for (final MapEntry(:key) in fresh.entries)
        if (!_bodyHeaders.contains(key.toLowerCase())) key.toLowerCase(),
    };
    if (names.isEmpty) return cached;
    var headers = cached.headers;
    for (final name in names) {
      headers = headers.reset(name);
    }
    for (final MapEntry(:key, :value) in fresh.entries) {
      if (names.contains(key.toLowerCase())) headers = headers.add(key, value);
    }
    return adoptResponse(status: cached.status, reason: cached.reason, headers: headers, bytes: cached.bytes);
  }

  static const Set<String> _bodyHeaders = {
    'content-length',
    'content-encoding',
    'content-range',
    'content-type',
    'transfer-encoding',
  };
}
