import 'package:clock/clock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

import 'failures.dart';

/// A wire of our own that adds the API key to each request as the query
/// parameter `key`. Pixabay has no header for the key.
///
/// The key is a secret. Thus the `VerboseWire` of the client hides the
/// `key` field.
final class ApiKeyWire implements Wire {
  const ApiKeyWire(this.origin, this.key);

  /// The wire that gets the request with the key.
  final Wire origin;

  /// The API key.
  final String key;

  @override
  Future<Result<Response>> send(Request request) =>
      origin.send(request.copyWith(uri: request.uri.queryParam('key', key)));
}

/// The rate limit that the last reply of Pixabay reported.
///
/// All requests share one state, because the limit is for the API key.
final class RateLimitState {
  RateLimitState({DateTime Function()? now}) : _now = now ?? (() => clock.now());

  final DateTime Function() _now;

  /// The limits of the last reply, or `null` before the first reply.
  RateLimits? get last => _last;
  RateLimits? _last;
  DateTime? _resetAt;

  /// Records the limits of [headers], if the reply has them.
  void record(Headers headers) {
    final limits = RateLimits.of(headers);
    if (limits == null) return;
    _last = limits;
    _resetAt = _now().add(limits.reset);
  }

  /// The time until the window resets, if no request is left in it.
  /// Otherwise `null`.
  Duration? get blockedFor {
    final resetAt = _resetAt;
    if (_last?.remaining != 0 || resetAt == null) return null;
    final left = resetAt.difference(_now());
    return left > Duration.zero ? left : null;
  }
}

/// A wire of our own that obeys the rate limit before Pixabay must refuse.
///
/// Each reply of Pixabay says how many requests are left in the window of 60
/// seconds, and when the window resets. When no request is left, this wire
/// gives a [RateLimitFailure] at once, and sends nothing, until the reset.
/// A request that a cache answers does not reach this wire. Thus the app can
/// still show the pages that it has.
final class RateLimitWire implements Wire {
  const RateLimitWire(this.origin, this.state, {this.onHeldBack});

  /// The wire that sends the request.
  final Wire origin;

  /// The limit of the API key.
  final RateLimitState state;

  /// Called for each request that the wire holds back.
  final void Function()? onHeldBack;

  @override
  Future<Result<Response>> send(Request request) async {
    if (state.blockedFor case final wait?) {
      onHeldBack?.call();
      return Err(
        RateLimitFailure(
          429,
          'No request is left in this window of the Pixabay rate limit. The app waits for the reset.',
          retryAfter: wait,
          limit: state.last?.limit,
          remaining: 0,
          local: true,
        ),
      );
    }
    final result = await origin.send(request);
    if (result case Ok(:final value)) state.record(value.headers);
    return result;
  }
}

/// A [ResponseStore] of our own that forgets a response after [maxAge].
///
/// Pixabay asks each app to cache the results of a request for 24 hours. The
/// `webformatURL` of an image is also valid for 24 hours. Thus a kept page
/// must not be older than that.
///
/// The store keeps [maxEntries] responses at most. When it is full, it
/// removes the response that it used least recently, as
/// [MemoryResponseStore] does.
final class ExpiringStore implements ResponseStore {
  ExpiringStore({this.maxEntries = 1000, this.maxAge = const Duration(hours: 24), DateTime Function()? now})
    : _now = now ?? (() => clock.now());

  /// The maximum number of responses.
  final int maxEntries;

  /// The age at which a response is old.
  final Duration maxAge;

  final DateTime Function() _now;

  /// The responses and the times they were kept, from the least recently
  /// used to the most recently used.
  final Map<String, (DateTime, Response)> _entries = {};

  /// The number of responses in the store.
  int get length => _entries.length;

  @override
  Response? read(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    final (written, response) = entry;
    if (_now().difference(written) >= maxAge) return null;
    _entries[key] = entry;
    return response;
  }

  @override
  void write(String key, Response response) {
    _entries
      ..remove(key)
      ..[key] = (_now(), response);
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  @override
  void remove(String key) => _entries.remove(key);

  @override
  void clear() => _entries.clear();
}
