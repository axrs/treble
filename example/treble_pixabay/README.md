# treble_pixabay

A Flutter app for Android and Windows that searches the photos of
[Pixabay](https://pixabay.com) with Treble. It shows these parts of Treble:

| Feature | Where |
| --- | --- |
| One pool of connections for all requests | `PixabayClient.pooled` in `lib/src/pixabay/pixabay_client.dart` |
| Cached pages and images, for 24 hours at most (`CachingWire`) | `PixabayClient`, `ExpiringStore` in `lib/src/pixabay/wires.dart` |
| A search with a debounce, and a cancel of the search in flight | `GalleryFeed` in `lib/src/feed/gallery_feed.dart` |
| Paging when the grid comes near its end | `GalleryScreen` in `lib/src/ui/gallery_screen.dart` |
| A cancel of each download when its tile leaves the screen | `PhotoThumbnail` in `lib/src/ui/thumbnail.dart` |
| The rate limit of Pixabay: hold requests back before a 429 | `RateLimitWire` in `lib/src/pixabay/wires.dart` |
| Typed failures with `dispatch`: rate limit, API key, server, network | `lib/src/pixabay/failures.dart`, `PixabayClient` |
| A wait after a rate limit, then a new attempt | `GalleryFeed`, `lib/src/ui/failure_view.dart` |
| A `retryWhen` rule: send a 5xx again, but not a 429 | `PixabayClient.retryWhen` |
| A size limit for each body (`BodyLimitWire`) | `PixabayClient` |
| A log of each request in debug builds (`VerboseWire`) | `lib/main.dart`, `PixabayClient` |
| A debug menu that causes failures on purpose | `FaultWire` in `lib/src/pixabay/faults.dart` |
| Wires and stores of your own | `ApiKeyWire`, `RateLimitWire`, `ExpiringStore`, `MeteredWire`, `CountingStore` |
| Tests with `MkWire`, `FakeWire`, and `MkServerContainer` | `../../test` |

The bar at the bottom of the app counts the network requests, the requests
in flight, the cache hits, the cancels, the requests left in the rate limit
window, and the requests that the app held back. Scroll fast, or type a new
search, and the count of cancels goes up.

## Run the app

1. Make a free account at <https://pixabay.com>. Your API key is on
   <https://pixabay.com/api/docs/> when you are signed in.
2. Copy `pixabay.example.json` to `pixabay.json`, and add your key. Git
   ignores `pixabay.json`.
3. Run the app:

   ```sh
   flutter run -d windows --dart-define-from-file=pixabay.json
   flutter run -d <android-device> --dart-define-from-file=pixabay.json
   ```

## The rules of the Pixabay API

The [API docs](https://pixabay.com/api/docs/) ask each app to do these
things. The app does them with Treble:

| Rule | How the app obeys it |
| --- | --- |
| 100 requests in 60 seconds for each key. Each reply has `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `X-RateLimit-Reset`. | `RateLimitWire` reads the headers. When no request is left, it holds the next requests back until the reset. Pixabay never needs to reply 429. |
| Cache the results of each request for 24 hours. | Each `CachingWire` uses an `ExpiringStore`, which forgets a response after 24 hours. The `webformatURL` of an image is also valid for 24 hours. |
| Show where the images come from. | The bar at the bottom says "Images from Pixabay". The detail view names the photographer and links to the page of the image. |
| Do not hotlink images permanently. | The app shows the images of a search only while it runs, and keeps their bytes in memory. |

The API key is a query parameter, `key`. `ApiKeyWire` adds it to each
search request. The images need no key, so their requests do not have it.

## How it works

### One client, one pool

```dart
final pool = SharedClient(create: () => pooledClient(maxConnectionsPerHost: 6, ...));
final network = MeteredWire(HttpWire(client: pool.client), meter);
```

The search API (`pixabay.com/api/`) and the images (`pixabay.com/get/...`)
share `network`. They are on the same host, so they also share the
connections. The pool keeps the connections open between requests. It lets
a maximum of 6 requests to each host run in parallel. The other requests
wait for a free connection.

The wires of the search API, from the outside in:

```text
ApiKeyWire -> VerboseWire (debug) -> CachingWire -> RateLimitWire -> BodyLimitWire -> RetryWire -> MeteredWire -> HttpWire
```

`RateLimitWire` is inside `CachingWire`: a page that the cache has needs no
request, so the rate limit does not stop it. `VerboseWire` is inside
`ApiKeyWire`, so it sees the key, and writes it as `<hidden>`.

### Cancellations

- **Search.** `GalleryFeed.search` waits 400 ms after the last key. A new
  search cancels the `CancelToken` of the old search. The page request of the
  old search stops, also when it is in flight, and gives a
  `CancelledFailure`. A late reply cannot replace the new results.
- **Thumbnails.** Each `PhotoThumbnail` owns a `CancelToken`, and cancels it
  in `dispose`. The grid builds tiles lazily, and keeps only 200 px of tiles
  off the screen (`cacheExtent`). Thus a tile that scrolls away, or that a
  new search removes, cancels its download. A request that waits in the pool
  for a connection never starts.

### Cached results

Each `CachingWire` keeps 100 pages or 400 images at most, for 24 hours at
most. When you scroll back, or type a search again, the store answers and
nothing goes to the network. The cache gives the same bytes object again,
so Flutter's image cache also finds the decoded image.

### Failures

`PixabayClient` changes each reply into a value or a typed failure with
`dispatch`. All failures extend `HttpFailure` of Treble, so the app handles
them in one `switch` next to the failures of Treble (`describeFailure` in
`lib/src/ui/failure_view.dart`).

| Reply or failure | Failure | `RetryWire` | What the app does |
| --- | --- | --- | --- |
| 429 | `RateLimitFailure`, with `retryAfter` from `X-RateLimit-Reset` (or `Retry-After`) | no | Counts down, then tries again by itself |
| No request left in the window | `RateLimitFailure` with `local: true`, from `RateLimitWire` | no | The same, and Pixabay gets nothing |
| 400 about the key, 401, 403 | `ApiKeyFailure` | no | Asks you to check `PIXABAY_API_KEY` |
| 5xx | `PixabayFailure` (`retryable`) | yes, one time | Shows "Pixabay has a problem" |
| other 4xx | `PixabayFailure`, with the text of Pixabay | no | Shows the text |
| no network | `ConnectionFailure` | yes, one time | Shows "No connection" |
| too slow | `TimeoutFailure` | yes, one time | Shows "Pixabay took too long" |
| not a search reply | `DecodeFailure` | no | Shows "Unexpected reply" |

A failure of the first page fills the screen. A failure of a later page
keeps the images, and shows a bar under the grid. After a rate limit, the
feed sends nothing until the wait ends. A new search ends the wait.

### Debug builds

In a debug build (`kDebugMode`), the app adds two things:

- **A log.** A `VerboseWire` writes each request and result to the console,
  for example `[treble] GET https://pixabay.com/api/?key=<hidden>&q=cats...`.
  It is outside the caches, so it also shows each call that a cache answers.
- **A bug menu** in the app bar. It makes the next search request fail with
  a 429, a spent quota (`X-RateLimit-Remaining: 0`), no network, a timeout, a
  server error that `RetryWire` recovers from, or a bad API key. A
  `FaultWire` next to the transport gives the failure, so it goes through
  the same wires as a real failure.

A release build has neither.

## Tests

```sh
flutter test
```

| File | What it shows |
| --- | --- |
| `test/pixabay/pixabay_client_test.dart` | `MkWire` with conditions (`hasRoute`, `hasQuery`, `hasPath`), `allAnswersUsed`. A verbose client that writes its requests to the test output. The query parameters, the paging, the caches and their 24 hours, the thumbnails, and the cancels. |
| `test/pixabay/errors_test.dart` | Each status as a typed failure, the requests that `RateLimitWire` holds back, `retryWhen`, the `VerboseWire` log with the key hidden, and each fault of the debug menu. |
| `test/feed/gallery_feed_test.dart` | `FakeWire.handler` that holds each request until the test replies. The debounce, the cancel of a search in flight, the paging, and the wait after a rate limit, with `fakeAsync`. |
| `test/ui/gallery_screen_test.dart` | Widget tests: a tile that leaves the tree, or scrolls off the screen, cancels its download. Typing searches after the debounce. The rate-limit countdown, the bar of a failed page, and the debug menu. |
| `test/pixabay/pooled_http_test.dart` | `MkServerContainer`: real HTTP through the pooled `HttpWire`. |

`HeldWire` in `test/support/fixtures.dart` is a small helper on
`FakeWire.handler`. It stops a request when its token is cancelled, as
`HttpWire` does. The app reads the time from `package:clock`, so
`fakeAsync` also controls the rate limit windows and the cache age.

## Platforms

The app has only the `android` and `windows` platform folders. The Android
manifest asks for the `INTERNET` permission. To build for Android, use a JDK
that the Gradle version in `android/gradle/wrapper` supports, for example
JDK 21 (`flutter config --jdk-dir <path>`).
