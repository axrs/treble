import 'dart:typed_data';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

import 'failures.dart';
import 'faults.dart';
import 'photos.dart';
import 'traffic.dart';
import 'wires.dart';

/// The one client of the app for Pixabay.
///
/// It shows these parts of Treble:
///
/// - **One connection pool.** The search API and the images (on
///   `pixabay.com` and `cdn.pixabay.com`) send through one `HttpWire` with
///   one pooled client. The connections stay open between requests.
/// - **Cached results.** A `CachingWire` keeps the search pages, and another
///   keeps the image bytes, each for 24 hours at most, as Pixabay asks.
/// - **Cancellations.** Each method takes a `CancelToken`. A cancel stops the
///   network transfer and gives a `CancelledFailure`.
/// - **Rate limits.** `RateLimitWire` reads the `X-RateLimit-*` headers, and
///   holds back the requests when no request is left in the window.
/// - **Failures.** `dispatch` changes each status into a value or a typed
///   failure, for example a [RateLimitFailure]. `RetryWire` sends a 5xx
///   again, but not a 429.
/// - **A log.** With a log function, a `VerboseWire` writes each request and
///   result, with the API key hidden.
///
/// Make one client when the app starts and share it. Call [close] at the end.
final class PixabayClient {
  /// Creates a client that sends through [transport].
  ///
  /// Tests give a mock transport, for example `MkWire`. The app uses
  /// [PixabayClient.pooled].
  ///
  /// With [log], each request and result goes to that function. With
  /// [faults], the search requests can fail on purpose (see [FaultWire]).
  PixabayClient({
    required Wire transport,
    required String apiKey,
    TrafficMeter? meter,
    RateLimitState? rateLimit,
    Uri? apiBase,
    this.perPage = 50,
    Duration retryDelay = const Duration(milliseconds: 400),
    int pageCacheSize = 100,
    int imageCacheSize = 400,
    DateTime Function()? now,
    void Function(String message)? log,
    this.faults,
    Future<void> Function()? onClose,
  }) : meter = meter ?? TrafficMeter(),
       rateLimit = rateLimit ?? RateLimitState(now: now),
       _onClose = onClose {
    final faults = this.faults;
    // All requests share this wire, and with it the pool of the transport.
    final network = MeteredWire(faults == null ? transport : FaultWire(transport, faults), this.meter);
    final retry = RetryWire.decorator(attempts: 2, delay: retryDelay, retryWhen: retryWhen);
    // The log wire is outside the caches. Thus it sees each call, also a call
    // that a cache answers. It hides the `key` query parameter.
    WireDecorator verbose({int maxBody = 600}) => log == null
        ? (origin) => origin
        : VerboseWire.decorator(
            log: (m) => log('$m'),
            maxBody: maxBody,
            hiddenFields: {...VerboseWire.defaultHiddenFields, 'key'},
          );

    // The order matters. The request goes in from the last wire:
    // key -> verbose -> cache -> rate limit -> body limit -> retry -> metered -> transport.
    _api =
        Api(
              base: apiBase ?? Uri.parse('https://pixabay.com/api/'),
              wire: network,
              headers: Headers.of({'Accept': 'application/json'}),
              timeouts: const Timeouts(connect: Duration(seconds: 10), request: Duration(seconds: 20)),
            )
            .through(retry)
            .through(BodyLimitWire.decorator(maxBytes: 4 * 1024 * 1024))
            // This wire is inside the cache. A cached page needs no request.
            // Thus the rate limit does not stop it.
            .through((origin) => RateLimitWire(origin, this.rateLimit, onHeldBack: this.meter.heldBackOne))
            .through(_cache(pageCacheSize, now))
            .through(verbose())
            // This wire is outside the cache. Thus the cache key has the API
            // key, and the log hides it.
            .through((origin) => ApiKeyWire(origin, apiKey));

    // The images have full addresses, so this is a Request, not an Api. Each
    // thumbnail is a copy with its own address and cancel token.
    _images =
        Request(
              uri: Uri.https('pixabay.com'),
              wire: network,
              timeouts: const Timeouts(connect: Duration(seconds: 10), socket: Duration(seconds: 15)),
            )
            .through(retry)
            .through(BodyLimitWire.decorator(maxBytes: 8 * 1024 * 1024))
            .through(_cache(imageCacheSize, now))
            .through(verbose(maxBody: 0));
  }

  /// Creates a client with one shared pool of connections.
  ///
  /// [maxConnectionsPerHost] limits the parallel downloads to each host. The
  /// other requests wait in the pool for a free connection. A cancel also
  /// removes a request that waits.
  factory PixabayClient.pooled({
    required String apiKey,
    int maxConnectionsPerHost = 6,
    Uri? apiBase,
    TrafficMeter? meter,
    void Function(String message)? log,
    FaultInjector? faults,
  }) {
    final pool = SharedClient(
      create: () => pooledClient(
        maxConnectionsPerHost: maxConnectionsPerHost,
        idleTimeout: const Duration(seconds: 30),
        connectTimeout: const Duration(seconds: 10),
      ),
    );
    return PixabayClient(
      transport: HttpWire(client: pool.client),
      apiKey: apiKey,
      apiBase: apiBase,
      meter: meter,
      log: log,
      faults: faults,
      onClose: pool.close,
    );
  }

  /// Reads the API key from `--dart-define=PIXABAY_API_KEY=...`, or returns
  /// `null` when it is not set.
  static String? keyFromEnvironment() {
    const key = String.fromEnvironment('PIXABAY_API_KEY');
    return key.isEmpty ? null : key;
  }

  /// The number of images in each page: 3 to 200.
  final int perPage;

  /// The counts of the network requests, the cache hits, and the cancels.
  final TrafficMeter meter;

  /// The rate limit that Pixabay reported last.
  final RateLimitState rateLimit;

  /// The faults to cause on purpose, or `null`. The app sets it in debug
  /// mode only.
  final FaultInjector? faults;

  final Future<void> Function()? _onClose;
  late final Api _api;
  late final Request _images;

  /// The rule of `RetryWire`. It selects the results to send again.
  ///
  /// A 5xx and a failure of the network can stop soon. A 429 cannot, because a
  /// new attempt at once makes the wait longer.
  static bool retryWhen(Result<Response> result) => switch (result) {
    Ok(value: Response(status: 429)) => false,
    Ok(value: Response(status: >= 500)) => true,
    Ok() => false,
    Err(:final failure) => failure.retryable,
  };

  /// Gets one [page] of images. The first page is `1`.
  ///
  /// With an empty [query], the page is from the popular images that the
  /// editors chose. Pixabay takes 100 characters of search text at most.
  Future<Result<PhotoPage>> search({String query = '', int page = 1, CancelToken? cancelToken}) {
    var text = query.trim();
    if (text.length > 100) text = text.substring(0, 100);
    return _api
        .get(
          '',
          query: {
            if (text.isNotEmpty) 'q': text else 'editors_choice': 'true',
            'image_type': 'photo',
            'safesearch': 'true',
            'order': 'popular',
            'page': page,
            'per_page': perPage,
          },
          cancelToken: cancelToken,
        )
        .andThen(
          (r) => r.rest.dispatch(
            classes: {
              StatusClass.success: (r) =>
                  r.json.decode((json) => PhotoPage.fromJson(json, page: page, perPage: perPage)),
            },
            statuses: _refusals(),
            otherwise: (r) => Err(PixabayFailure.of(r)),
          ),
        );
  }

  /// Gets the bytes of [photo] in [size].
  Future<Result<Uint8List>> thumbnail(
    Photo photo, {
    ThumbnailSize size = ThumbnailSize.medium,
    CancelToken? cancelToken,
  }) => _images
      .copyWith(uri: photo.thumbnail(size), cancelToken: () => cancelToken)
      .fetch()
      .andThen(
        (r) => r.rest.dispatch(
          classes: {
            StatusClass.success: (r) => Ok(switch (r.bytes) {
              final Uint8List bytes => bytes,
              final bytes => Uint8List.fromList(bytes),
            }),
          },
          statuses: _refusals(),
          otherwise: (r) => Err(PixabayFailure.of(r)),
        ),
      );

  /// Closes the pool and its connections.
  Future<void> close() async => _onClose?.call();

  /// The statuses that have a failure of their own.
  static Map<int, StatusHandler<T>> _refusals<T>() => {
    429: (r) => Err(RateLimitFailure.of(r)),
    400: (r) => Err(PixabayFailure.isAboutKey(r) ? ApiKeyFailure(r) : PixabayFailure.of(r)),
    401: (r) => Err(ApiKeyFailure(r)),
    403: (r) => Err(ApiKeyFailure(r)),
  };

  /// A cache that keeps each response for 24 hours at most, and counts its
  /// hits.
  WireDecorator _cache(int size, DateTime Function()? now) => CachingWire.decorator(
    store: CountingStore(ExpiringStore(maxEntries: size, now: now), meter),
  );
}
