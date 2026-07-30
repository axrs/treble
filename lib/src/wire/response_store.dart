import '../core/headers.dart';
import '../core/request.dart';
import '../core/response.dart';

/// A mutable store of responses for the wires that cache.
abstract interface class ResponseStore {
  /// Returns the response for [key], or `null`.
  Response? read(String key);

  /// Keeps [response] for [key].
  void write(String key, Response response);

  /// Removes the response for [key].
  void remove(String key);

  /// Removes all responses.
  void clear();
}

/// A [ResponseStore] that keeps the responses in memory.
///
/// The store keeps a maximum of [maxEntries] responses. When it is full, it
/// removes the response that it used least recently. Thus a long-lived app
/// that requests many different addresses does not use more and more
/// memory.
final class MemoryResponseStore implements ResponseStore {
  /// Creates a store that keeps a maximum of [maxEntries] responses.
  ///
  /// If [maxEntries] is `null`, the store has no limit. A value of `0` or
  /// less keeps no responses.
  MemoryResponseStore({this.maxEntries = 1000});

  /// The maximum number of responses, or `null` for no limit.
  final int? maxEntries;

  /// The responses, from the least recently used to the most recently used.
  final Map<String, Response> _responses = {};

  /// The number of responses in the store.
  int get length => _responses.length;

  @override
  Response? read(String key) {
    final response = _responses.remove(key);
    if (response != null) _responses[key] = response;
    return response;
  }

  @override
  void write(String key, Response response) {
    _responses
      ..remove(key)
      ..[key] = response;
    final limit = maxEntries;
    while (limit != null && _responses.isNotEmpty && _responses.length > limit) {
      _responses.remove(_responses.keys.first);
    }
  }

  @override
  void remove(String key) => _responses.remove(key);

  @override
  void clear() => _responses.clear();
}

/// Whether a caching wire can keep [response].
///
/// A wire keeps only a complete success. That is a status from 200 to 299,
/// but not 206 (a part of the body). Thus a failure, for example a 503,
/// does not stay in the store. A wire also does not keep a response with
/// `Cache-Control: no-store` (see [isNoStore]).
bool isCacheable(Response response) =>
    response.status >= 200 && response.status < 300 && response.status != 206 && !isNoStore(response.headers);

/// Whether [headers] have the `no-store` directive of `Cache-Control`.
///
/// With it, the server tells each cache not to keep the response, for
/// example because it has private data. RFC 9111 specifies the directive.
/// The comparison ignores letter case. The public libraries do not export
/// this function.
bool isNoStore(Headers headers) => headers
    .values('Cache-Control')
    .expand((value) => value.split(','))
    .any((directive) => directive.split('=').first.trim().toLowerCase() == 'no-store');

/// The response headers that a caching wire does not keep, because they
/// belong to one session. A kept response goes to each later caller.
const Set<String> sessionHeaders = {'set-cookie', 'set-cookie2'};

/// Returns [response] with no header of [sessionHeaders], for a store.
///
/// A response with a cookie of one user must not give that cookie to the
/// next caller. The caller of the request still gets the full response.
Response storable(Response response) {
  var headers = response.headers;
  for (final name in sessionHeaders) {
    headers = headers.reset(name);
  }
  if (headers == response.headers) return response;
  return adoptResponse(status: response.status, reason: response.reason, headers: headers, bytes: response.bytes);
}

/// Returns the store key of [request], made from its URI and its headers.
String storeKey(Request request) => '${request.uri}\n${headerKey(request.headers)}';

/// Returns a key of [headers] for a store.
///
/// The key does not change with the letter case of the names or with the
/// sequence of different names. The sequence of the values of one name
/// stays, because it can change the meaning.
String headerKey(Headers headers) {
  final map = headers.toMap();
  final names = map.keys.toList()..sort();
  return [for (final name in names) '$name: ${map[name]!.join('\n  ')}'].join('\n');
}

/// Whether [pattern] selects [request] as a request that flushes a cache.
///
/// The pattern matches if it matches the path, for example `/v1/users`, or
/// the path and the query, for example `/v1/users?page=2`. Thus a pattern
/// with an anchor at the end, for example `^/v1/users$`, matches a request
/// with no query. A pattern can also select a query, for example
/// `?refresh=1`. A request with no query has no `?` in its text.
bool isFlushRequest(Pattern? pattern, Request request) {
  if (pattern == null) return false;
  final uri = request.uri;
  if (pattern.allMatches(uri.path).isNotEmpty) return true;
  return uri.hasQuery && pattern.allMatches('${uri.path}?${uri.query}').isNotEmpty;
}

/// The number of flushes of each store or file cache.
final Expando<_Count> _flushes = Expando('flushes');

final class _Count {
  int value = 0;
}

/// Returns the number of flushes of [store] that a caching wire made.
///
/// A wire reads it before it sends a request, and keeps the response only
/// if the number did not change. Thus a request that started before a
/// flush does not put old data back in the store.
int flushCount(Object store) => (_flushes[store] ??= _Count()).value;

/// Records one flush of [store].
void markFlushed(Object store) => (_flushes[store] ??= _Count()).value++;
