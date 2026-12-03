import 'package:treble/treble.dart';

/// A refusal from Pixabay, with the text of its error body.
///
/// The set of failures of Treble is open. These classes extend [HttpFailure].
/// The app handles them next to the failures of Treble, for example
/// [ConnectionFailure] and [TimeoutFailure].
///
/// `PixabayClient` makes one of these failures with `dispatch`:
///
/// | Status | Failure |
/// | --- | --- |
/// | 429 | [RateLimitFailure] |
/// | 400 about the key, 401, 403 | [ApiKeyFailure] |
/// | 5xx | [PixabayFailure], which `RetryWire` sends again |
/// | other | [PixabayFailure] |
class PixabayFailure extends HttpFailure {
  const PixabayFailure(this.status, super.message);

  /// Makes the failure from a reply that is not a success.
  factory PixabayFailure.of(Response response) => PixabayFailure(response.status, describe(response));

  /// The HTTP status of the reply.
  final int status;

  /// The server can be busy for a short time. Thus `RetryWire` sends a 5xx
  /// again.
  @override
  bool get retryable => status >= 500;

  /// The text of a reply that is not a success.
  ///
  /// Pixabay sends plain text, for example `API rate limit exceeded`.
  static String describe(Response response) {
    final text = response.text.valueOr('').trim();
    final reason = switch (text) {
      '' => response.reason.isEmpty ? 'The request failed.' : response.reason,
      _ when text.length > 200 => '${text.substring(0, 200)}...',
      _ => text,
    };
    return 'Pixabay replied ${response.status}: $reason';
  }

  /// Whether a 400 reply is about the API key, for example
  /// `[ERROR 400] "key" is wrong or missing.`
  static bool isAboutKey(Response response) => response.text.valueOr('').toLowerCase().contains('key');
}

/// Pixabay refused the API key.
final class ApiKeyFailure extends PixabayFailure {
  ApiKeyFailure(Response response) : super(response.status, PixabayFailure.describe(response));
}

/// The rate limit of the API key. By default, the limit is 100 requests in 60
/// seconds.
///
/// Pixabay replies 429. The app can also see the limit first, from the
/// `X-RateLimit-Remaining` header of the last reply. Then `RateLimitWire` gives
/// this failure and sends nothing. In this case, [local] is `true`.
///
/// [retryable] is `false`, because a new attempt at once makes the wait longer.
/// The feed waits for [retryAfter], and then tries again.
final class RateLimitFailure extends PixabayFailure {
  const RateLimitFailure(
    super.status,
    super.message, {
    this.retryAfter,
    this.limit,
    this.remaining,
    this.local = false,
  });

  /// Reads the limits from the headers of a 429 reply.
  ///
  /// `X-RateLimit-Reset` is the number of seconds until the window of the
  /// limit resets. A standard `Retry-After` header also works.
  factory RateLimitFailure.of(Response response) {
    final limits = RateLimits.of(response.headers);
    final retryAfter = switch (_int(response.headers, 'Retry-After')) {
      final seconds? => Duration(seconds: seconds),
      null => limits?.reset,
    };
    return RateLimitFailure(
      response.status,
      PixabayFailure.describe(response),
      retryAfter: retryAfter,
      limit: limits?.limit,
      remaining: limits?.remaining,
    );
  }

  /// The time to wait before a new attempt, or `null` if Pixabay did not say.
  final Duration? retryAfter;

  /// The number of requests in each window, if Pixabay said.
  final int? limit;

  /// The requests left in the window, if Pixabay said.
  final int? remaining;

  /// Whether the app stopped the request itself, before it went to Pixabay.
  final bool local;

  @override
  bool get retryable => false;
}

/// The rate limit headers of one Pixabay reply.
final class RateLimits {
  const RateLimits({required this.limit, required this.remaining, required this.reset});

  /// Reads `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and
  /// `X-RateLimit-Reset`, or returns `null` if one is not there.
  static RateLimits? of(Headers headers) => switch ((
    _int(headers, 'X-RateLimit-Limit'),
    _int(headers, 'X-RateLimit-Remaining'),
    _int(headers, 'X-RateLimit-Reset'),
  )) {
    (final limit?, final remaining?, final reset?) => RateLimits(
      limit: limit,
      remaining: remaining,
      reset: Duration(seconds: reset),
    ),
    _ => null,
  };

  /// The number of requests in each window.
  final int limit;

  /// The requests left in the window.
  final int remaining;

  /// The time until the window resets.
  final Duration reset;
}

int? _int(Headers headers, String name) => int.tryParse(headers.values(name).firstOrNull?.trim() ?? '');
