import 'package:treble/treble.dart';

/// A failure that the debug menu of the app can cause on purpose.
enum Fault {
  /// Pixabay replies 429 with `X-RateLimit-Reset: 15`.
  rateLimit('Rate limit (429)', 1),

  /// The reply says that no request is left in the window. The next
  /// requests do not go to Pixabay until the window resets.
  quotaSpent('Quota spent (X-RateLimit-Remaining: 0)', 1),

  /// The network is down for each attempt.
  offline('No network', 2),

  /// Each attempt takes too long.
  timeout('Timeout', 2),

  /// Pixabay replies 503 one time. `RetryWire` sends again, and the page
  /// arrives.
  serverError('Server error (503, recovers)', 1),

  /// Pixabay refuses the API key with 400.
  badKey('Bad API key (400)', 1)
  ;

  const Fault(this.label, this.attempts);

  /// The text of the menu entry.
  final String label;

  /// The number of requests that get the fault. The client sends a page
  /// two times at most (`RetryWire`). Thus 2 fails all attempts.
  final int attempts;
}

/// The faults that the next search requests get.
final class FaultInjector {
  Fault? _fault;
  int _left = 0;

  /// Makes the next [Fault.attempts] search requests fail with [fault].
  void arm(Fault fault) {
    _fault = fault;
    _left = fault.attempts;
  }

  Fault? _take() {
    final fault = _fault;
    if (fault == null) return null;
    if (--_left <= 0) _fault = null;
    return fault;
  }
}

/// A wire of our own. It gives the fault of the [FaultInjector] in place of a
/// search reply.
///
/// The wire is next to the transport. Thus the failure goes through the same
/// wires as a real failure. These wires are `RateLimitWire`, `RetryWire`, the
/// cache, and the meter.
final class FaultWire implements Wire {
  const FaultWire(this.origin, this.injector);

  /// The transport.
  final Wire origin;

  /// The source of the faults.
  final FaultInjector injector;

  @override
  Future<Result<Response>> send(Request request) async {
    if (request.uri.path != '/api/') return origin.send(request);
    return switch (injector._take()) {
      null => origin.send(request),
      Fault.rateLimit => Ok(_text(429, 'Too Many Requests', 'API rate limit exceeded', remaining: 0)),
      // A real page, but the window has no request left.
      Fault.quotaSpent =>
        origin
            .send(request)
            .then(
              (result) => result.map(
                (r) => DefaultResponse(
                  status: r.status,
                  reason: r.reason,
                  headers: _limits(r.headers.reset('X-RateLimit-Remaining').reset('X-RateLimit-Reset'), remaining: 0),
                  bytes: r.bytes,
                ),
              ),
            ),
      Fault.offline => const Err(ConnectionFailure('Simulated: the network is down.')),
      Fault.timeout => const Err(TimeoutFailure('Simulated: the request time was too long.')),
      Fault.serverError => Ok(_text(503, 'Service Unavailable', 'Simulated: over capacity.')),
      Fault.badKey => Ok(_text(400, 'Bad Request', '[ERROR 400] "key" is wrong or missing.')),
    };
  }

  static Headers _limits(Headers headers, {required int remaining}) => headers
      .reset('X-RateLimit-Limit')
      .add('X-RateLimit-Limit', '100')
      .add('X-RateLimit-Remaining', '$remaining')
      .add('X-RateLimit-Reset', '15');

  static Response _text(int status, String reason, String body, {int? remaining}) => DefaultResponse.text(
    status: status,
    reason: reason,
    body: body,
    headers: remaining == null
        ? Headers.of({'Content-Type': 'text/plain'})
        : _limits(Headers.of({'Content-Type': 'text/plain'}), remaining: remaining),
  );
}
