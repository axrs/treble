import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

/// Counts the events on the wires, so that the app can show them.
///
/// The counts change while widgets build, for example when a tile starts its
/// request in `initState`. Thus the meter tells its listeners in a microtask.
/// It tells them one time for many changes.
final class TrafficMeter extends ChangeNotifier {
  /// Requests that went to the network, because the cache did not have them.
  int get sent => _sent;
  int _sent = 0;

  /// Network requests that are not complete.
  int get inFlight => _inFlight;
  int _inFlight = 0;

  /// Network requests that the app cancelled before the reply.
  int get cancelled => _cancelled;
  int _cancelled = 0;

  /// Network requests that gave a failure that is not a cancel.
  int get failed => _failed;
  int _failed = 0;

  /// Requests that a cache answered, with no network request.
  int get cacheHits => _cacheHits;
  int _cacheHits = 0;

  /// The requests left in the rate limit window that Pixabay reported
  /// last, or `null`.
  int? get quotaRemaining => _quotaRemaining;
  int? _quotaRemaining;

  /// Requests that `RateLimitWire` held back, because no request was left
  /// in the window. They never went to Pixabay.
  int get heldBack => _heldBack;
  int _heldBack = 0;

  /// Records a request that the rate limit held back.
  void heldBackOne() {
    _heldBack++;
    _changed();
  }

  bool _scheduled = false;

  void _started() {
    _sent++;
    _inFlight++;
    _changed();
  }

  void _finished(Result<Response> result) {
    _inFlight--;
    switch (result) {
      case Ok(:final value):
        final quota = value.headers.values('X-RateLimit-Remaining').firstOrNull;
        _quotaRemaining = int.tryParse(quota ?? '') ?? _quotaRemaining;
      case Err(failure: CancelledFailure()):
        _cancelled++;
      case Err():
        _failed++;
    }
    _changed();
  }

  void _hit() {
    _cacheHits++;
    _changed();
  }

  void _changed() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      notifyListeners();
    });
  }
}

/// A wire of our own. It counts each request that gets to the network.
///
/// The wire is inside the caching wires, next to the transport. Thus a request
/// that a cache answers does not get to it.
final class MeteredWire implements Wire {
  const MeteredWire(this.origin, this.meter);

  /// The transport.
  final Wire origin;

  /// The meter that gets the counts.
  final TrafficMeter meter;

  @override
  Future<Result<Response>> send(Request request) async {
    meter._started();
    final result = await origin.send(request);
    meter._finished(result);
    return result;
  }
}

/// A [ResponseStore] of our own. It counts the requests that it answers.
final class CountingStore implements ResponseStore {
  const CountingStore(this.inner, this.meter);

  /// The store that keeps the responses.
  final ResponseStore inner;

  /// The meter that gets the cache hits.
  final TrafficMeter meter;

  @override
  Response? read(String key) {
    final response = inner.read(key);
    if (response != null) meter._hit();
    return response;
  }

  @override
  void write(String key, Response response) => inner.write(key, response);

  @override
  void remove(String key) => inner.remove(key);

  @override
  void clear() => inner.clear();
}
