import 'dart:async';

import '../core/http_failure.dart';
import '../core/result.dart';

/// A holder of one access token that many requests share.
///
/// The cache calls [fetch] on first use and keeps the token. If many
/// requests need a token at the same time, the cache calls [fetch] one time
/// only. Give [token] and [refresh] to a `TokenAuthWire`.
///
/// ```dart
/// final tokens = TokenCache(fetch: () => auth.login());
/// final api = Api(base: home, wire: const HttpWire())
///     .through(TokenAuthWire.decorator(token: tokens.token, refresh: tokens.refresh));
/// ```
///
/// The cache is mutable. Make one cache for each set of credentials, and
/// share it.
///
/// ## Concurrency
///
/// Dart runs the code of one isolate on one thread. Thus only the async
/// steps of different requests can interleave. The cache is safe for all
/// interleavings of [token], [refresh], and [clear]:
///
/// - Many calls during one fetch share that fetch.
/// - A fetch that started before [clear] does not keep its token.
/// - A call after [clear] does not use a fetch that started before it.
/// - A [fetch] function that uses this cache receives an [AuthFailure]. It does
///   not wait for itself.
/// - A fetch that takes longer than [timeout] gives an [AuthFailure]. The
///   next call starts a new fetch.
/// - A [refresh] of a token from before [clear] gives an [AuthFailure]. It
///   does not give the token of the new session to a request of the old
///   session.
///
/// ## Zones
///
/// The cache runs [fetch] in the zone where you created the cache. It does
/// not use the zone of the request that needs the token. Thus a zone of one
/// request does not change the fetch. For example, a request through a
/// `TrustedWire` does not make the login request accept each TLS
/// certificate.
///
/// Isolates do not share memory. Each isolate that receives a copy of the cache
/// has its own token and fetches its own token.
final class TokenCache {
  /// Creates a cache that fetches each new token with [fetch].
  ///
  /// A fetch that takes longer than [timeout] gives an [AuthFailure]. If
  /// [timeout] is `null`, a fetch has no time limit.
  TokenCache({required this.fetch, this.timeout = const Duration(seconds: 30)});

  /// The function that fetches a new token, for example with a login request.
  final FutureOr<Result<String>> Function() fetch;

  /// The maximum time for one fetch, or `null`.
  final Duration? timeout;

  /// The key of the zone value that marks the code of a fetch.
  final Object _zoneKey = Object();

  /// The zone of the code that created the cache. Each fetch runs in a child
  /// of it.
  final Zone _home = Zone.current;

  String? _token;
  Future<Result<String>>? _pending;

  /// The tokens that the cache kept since the last [clear], oldest first.
  final Set<String> _issued = {};

  /// The tokens of the sessions that [clear] ended, oldest first.
  final Set<String> _ended = {};

  /// The maximum size of [_issued] and [_ended].
  static const int _remembered = 16;

  /// The number that changes each time [clear] runs.
  ///
  /// A fetch keeps its token only if this number did not change.
  int _generation = 0;

  /// Returns the kept token, or fetches a new token with [fetch].
  Future<Result<String>> token() async {
    final kept = _token;
    return kept == null ? _load() : Ok(kept);
  }

  /// Fetches a new token in place of [stale], a token that the server refused.
  ///
  /// If a different request already got a new token, this method returns
  /// that token and does not call [fetch].
  Future<Result<String>> refresh(String stale) async {
    if (_ended.contains(stale)) {
      return const Err(AuthFailure('The session of the token ended. The cache was cleared.'));
    }
    final kept = _token;
    if (kept != null && kept != stale) return Ok(kept);
    _token = null;
    return _load();
  }

  /// Removes the kept token, and stops the use of a fetch in progress.
  ///
  /// The next call to [token] calls [fetch]. A fetch that started before
  /// this call does not keep its token. Call it when the session of the user
  /// ends.
  void clear() {
    _generation++;
    _ended.addAll(_issued);
    _issued.clear();
    _trim(_ended);
    _token = null;
    _pending = null;
  }

  Future<Result<String>> _load() {
    if (Zone.current[_zoneKey] == true) {
      return Future.value(
        const Err(AuthFailure('The fetch function of a TokenCache cannot use the same cache.')),
      );
    }
    final pending = _pending;
    if (pending != null) return pending;
    final next = _run(_generation);
    _pending = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_pending, next)) _pending = null;
      }),
    );
    return next;
  }

  Future<Result<String>> _run(int generation) async {
    try {
      // An async function makes a Future<Result<String>>. The future of the
      // caller can be a narrower type, for example Future<Ok<String>>. Such
      // a future cannot complete with the failure of the time limit.
      // The future must not complete with an error. An error does not move
      // from the zone of the cache to a zone with a different error handler.
      Future<Result<String>> call() async {
        try {
          return await fetch();
        } on Object catch (error) {
          return Err(AuthFailure('The token cannot be fetched.', cause: error));
        }
      }

      final work = _home.fork(zoneValues: {_zoneKey: true}).run(call);
      final limit = timeout;
      final result = limit == null
          ? await work
          : await work.timeout(limit, onTimeout: () => const Err(AuthFailure('The token fetch took too long.')));
      if (result case Ok(:final value) when generation == _generation) {
        _token = value;
        _issued
          ..remove(value)
          ..add(value);
        _trim(_issued);
        // A server can give a token again after a new login.
        _ended.remove(value);
      } else if (result case Ok(:final value) when !_issued.contains(value)) {
        // The fetch started before a clear. Its caller gets the token, but
        // the token belongs to the session that ended.
        _ended.add(value);
        _trim(_ended);
      }
      return result;
    } on Object catch (error) {
      return Err(AuthFailure('The token cannot be fetched.', cause: error));
    }
  }

  static void _trim(Set<String> tokens) {
    while (tokens.length > _remembered) {
      tokens.remove(tokens.first);
    }
  }
}
