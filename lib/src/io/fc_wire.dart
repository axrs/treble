import 'dart:convert';
import 'dart:typed_data';

import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import '../wire/response_store.dart';
import 'fc_cache.dart';

/// A [Wire] that keeps the bodies of `GET` responses in files.
///
/// The wire keeps a response only if the status is 200. The key is the full
/// URI, with the user information, and the request headers. Thus two hosts,
/// or two users with different credentials, do not share a body. The file
/// name is a hash of the key, so it does not show a credential. A kept
/// response has status 200 and the headers of the response, but not
/// `Set-Cookie`. The wire does not write a cookie to a file. It does not
/// keep a response with `Cache-Control: no-store`. The [flush] pattern can
/// match the path of a request, for example `/v1/users`, or its path and
/// query, for example `/v1/users?page=2`. For such a request, the wire
/// removes all kept bodies before it sends the request. It removes them
/// again when the request is complete. The server can apply the change at
/// any time while the request is in progress. Thus a body that a different
/// request got in that time does not stay in the cache. A request during a
/// flush asks the origin. If the flush cannot remove a file, for example
/// because a different process reads it, the wire does not read the cache.
/// It tries the flush again with the next request. The wires of one
/// directory share this state, also if each wire has its own [FcCache].
///
/// The key contains only the headers that the request has when it gets to
/// this wire. A wire that this wire wraps, for example a `TokenAuthWire`
/// that you add before this wire, adds its headers later. Then the key does
/// not have them, and different users can share a body. Add each wire that
/// adds credentials after this wire.
final class FcWire implements NamedWire {
  /// Creates a wire that sends through [origin] and keeps bodies in
  /// [cache].
  ///
  /// If [cache] is `null`, the wire uses the default [FcCache] directory.
  FcWire(this.origin, {this.flush, FcCache? cache}) : cache = cache ?? FcCache();

  /// Returns a [WireDecorator] that makes an [FcWire] with these options.
  ///
  /// If [cache] is `null`, this method creates one [FcCache]. All wires that
  /// the decorator makes use that cache.
  static WireDecorator decorator({Pattern? flush, FcCache? cache}) {
    final shared = cache ?? FcCache();
    return (origin) => FcWire(origin, flush: flush, cache: shared);
  }

  /// The wire that receives the requests that are not in the [cache].
  final Wire origin;

  /// The pattern of the requests that empty the [cache], or `null`.
  final Pattern? flush;

  /// The file cache of the kept bodies.
  final FcCache cache;

  @override
  String get name => 'FcWire';

  @override
  Future<Result<Response>> send(Request request) async {
    // The caches of one directory share the flush state and the count.
    final shared = fcCacheKey(cache);
    final state = _states[shared] ??= _FlushState();
    final flushing = isFlushRequest(flush, request);
    if (flushing) {
      await _flush(shared, state);
    } else if (state.dirty && state.active == 0) {
      // An earlier flush could not remove each file. Try again.
      await _flush(shared, state);
    }
    if (request.method != HttpMethod.get) {
      final result = await origin.send(request);
      // The server applied the change at some time during the request. A
      // body that a different request got in that time can be old.
      if (flushing) await _flush(shared, state);
      return result;
    }
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    final key = storeKey(request);
    final flushes = flushCount(shared);
    // During a flush, or after a flush that could not remove each file, a
    // file can be old. Then ask the origin.
    if (state.active == 0 && !state.dirty) {
      final kept = await cache.read(key);
      // A flush during the read can make the body old. Then ask the origin.
      if (kept != null && flushes == flushCount(shared)) return Ok(_decode(kept));
    }
    final result = await origin.send(request);
    // A flush during the request can make the response old. Do not keep it.
    final fresh = flushes == flushCount(shared);
    if (flushing) await _flush(shared, state);
    if (result case Ok(:final value) when value.status == 200 && !isNoStore(value.headers) && fresh) {
      final writing = flushCount(shared);
      await cache.write(key, _encode(value));
      // A flush can also start while the file is written. Then remove it.
      if (writing != flushCount(shared) && !await cache.remove(key)) state.dirty = true;
    }
    return result;
  }

  /// Removes all files of the [cache].
  ///
  /// The flush count of [shared] changes before and after the removal. Thus
  /// a request that overlaps the flush does not use or keep a body from
  /// before it. If the flush cannot remove a file, for example because a
  /// different process reads it, the [state] stays dirty. Then no request
  /// reads the [cache] until a later flush removes each file.
  Future<void> _flush(Object shared, _FlushState state) async {
    markFlushed(shared);
    state.active++;
    try {
      state.dirty = !await cache.invalidate();
    } finally {
      state.active--;
      markFlushed(shared);
    }
  }

  /// The flush state of each cache directory. A wire is new for each
  /// request, and can have its own [FcCache]. Thus the wires of one
  /// directory keep this state together.
  static final Expando<_FlushState> _states = Expando('FcWire');

  /// The bytes at the start of a file that has the headers and the body.
  ///
  /// A file without them is from an earlier version, and has only a body.
  static const List<int> _magic = [0, 0x54, 0x52, 0x42, 0x46, 0x43, 0x32, 0]; // \0TRBFC2\0

  /// Returns the file data for [response]: [_magic], the length of the
  /// headers as 4 bytes, the headers as JSON, and the body.
  static List<int> _encode(Response response) {
    final headers = utf8.encode(
      jsonEncode([
        for (final MapEntry(:key, :value) in response.headers.entries)
          if (!sessionHeaders.contains(key.toLowerCase())) [key, value],
      ]),
    );
    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..add((ByteData(4)..setUint32(0, headers.length)).buffer.asUint8List())
      ..add(headers)
      ..add(response.bytes);
    return out.takeBytes();
  }

  /// Returns the response for the file [data].
  static Response _decode(List<int> data) {
    final start = _magic.length + 4;
    var headers = const Headers.empty();
    var body = data;
    if (data.length >= start && _hasMagic(data)) {
      final size = ByteData.sublistView(Uint8List.fromList(data.sublist(_magic.length, start))).getUint32(0);
      try {
        final entries = jsonDecode(utf8.decode(data.sublist(start, start + size))) as List<Object?>;
        for (final entry in entries) {
          final [name as String, value as String] = entry! as List<Object?>;
          headers = headers.add(name, value);
        }
        body = data.sublist(start + size);
      } on Object {
        // The file is damaged. Use the data as the body, as before.
        headers = const Headers.empty();
      }
    }
    return adoptResponse(status: 200, reason: 'OK', headers: headers, bytes: frozenBytes(body));
  }

  static bool _hasMagic(List<int> data) {
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return true;
  }
}

/// The flush state of one [FcCache].
final class _FlushState {
  /// The number of flushes in progress.
  int active = 0;

  /// Whether the last flush could not remove each file.
  bool dirty = false;
}
