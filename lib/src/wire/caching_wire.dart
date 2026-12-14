import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'response_store.dart';

/// A [Wire] that keeps the responses of `GET` requests and uses them again.
///
/// Two requests use the same response if they have the same URI and the same
/// headers. The wire does not keep a failure, or a response with
/// `Cache-Control: no-store`. The kept response has no `Set-Cookie` header.
/// Thus a cookie of one caller does not go to the later callers. The caller
/// of the request gets the full response. The [flush] pattern can match the
/// path of a request, for example `/v1/users`, or its path and query, for
/// example `/v1/users?page=2`. For such a request, the wire removes all kept
/// responses before it sends the request. It removes them again when the
/// request is complete. The server can apply the change at any time while
/// the request is in progress. Thus a response that a different request got
/// in that time does not stay in the store. A request that overlaps a flush
/// does not keep its response.
///
/// A request makes a new wire for each `fetch`. Supply a [store] to keep the
/// responses between calls.
///
/// The key contains only the headers that the request has when it gets to
/// this wire. Add each wire that adds credentials, for example a
/// `TokenAuthWire`, after this wire. If this wire wraps the token wire, the
/// key has no token, and different users get the same response.
final class CachingWire implements NamedWire {
  /// Creates a wire that sends through [origin].
  ///
  /// If [store] is `null`, the wire creates its own [MemoryResponseStore].
  CachingWire(this.origin, {this.flush, ResponseStore? store}) : store = store ?? MemoryResponseStore();

  /// Returns a [WireDecorator] that makes a [CachingWire] with these options.
  ///
  /// If [store] is `null`, this method creates one [MemoryResponseStore].
  /// All wires that the decorator makes use that store. Thus the requests
  /// that use the decorator share the kept responses.
  ///
  /// ```dart
  /// final caching = CachingWire.decorator();
  /// request.through(caching);
  /// ```
  static WireDecorator decorator({Pattern? flush, ResponseStore? store}) {
    final shared = store ?? MemoryResponseStore();
    return (origin) => CachingWire(origin, flush: flush, store: shared);
  }

  /// The wire that receives the requests that are not in the [store].
  final Wire origin;

  /// The pattern of the requests that empty the [store], or `null`.
  final Pattern? flush;

  /// The store of the kept responses.
  final ResponseStore store;

  @override
  String get name => 'CachingWire';

  @override
  Future<Result<Response>> send(Request request) async {
    final flushing = isFlushRequest(flush, request);
    if (flushing) _flush();
    if (request.method != HttpMethod.get) {
      final result = await origin.send(request);
      // The server applied the change at some time during the request. A
      // response that a different request got in that time can be old.
      if (flushing) _flush();
      return result;
    }
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    final key = storeKey(request);
    final cached = store.read(key);
    if (cached != null) return Ok(cached);
    final flushes = flushCount(store);
    final result = await origin.send(request);
    // A flush during the request can make the response old. Do not keep it.
    final fresh = flushes == flushCount(store);
    if (flushing) _flush();
    if (result case Ok(:final value) when isCacheable(value) && fresh) {
      store.write(key, storable(value));
    }
    return result;
  }

  void _flush() {
    markFlushed(store);
    store.clear();
  }
}
