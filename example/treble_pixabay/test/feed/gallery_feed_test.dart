import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:treble/treble.dart';
import 'package:treble_pixabay/src/feed/gallery_feed.dart';
import 'package:treble_pixabay/src/pixabay/failures.dart';
import 'package:treble_pixabay/src/pixabay/pixabay_client.dart';

import '../support/fixtures.dart';

/// These tests hold each request in a `FakeWire.handler` until the test
/// replies. Thus a test can start a search, start a second search while the
/// first is in flight, and see that Treble cancels the first.
void main() {
  late HeldWire held;
  late GalleryFeed feed;

  const debounce = Duration(milliseconds: 400);

  /// The search text of a held request.
  String? queryOf(HeldRequest r) => r.request.uri.queryParameters['q'];

  /// The page number of a held request.
  int pageOf(HeldRequest r) => int.parse(r.request.uri.queryParameters['page']!);

  setUp(() {
    held = HeldWire();
    feed = GalleryFeed(
      PixabayClient(transport: held.wire, apiKey: 'key'),
      debounce: debounce,
    );
  });

  test("start shows the editors' choice at once", () {
    fakeAsync((async) {
      feed.start();
      async.elapse(Duration.zero);

      expect(held.requests.single.request.uri.queryParameters['editors_choice'], 'true');
      held.requests.single.json(hitsJson([1, 2], totalHits: 1000));
      async.elapse(Duration.zero);

      expect(feed.items.map((i) => i.id), [1, 2]);
      expect(feed.loading, isFalse);
    });
  });

  test('debounce: fast typing sends one search, for the last text', () {
    fakeAsync((async) {
      feed.search('c');
      async.elapse(const Duration(milliseconds: 150));
      feed.search('ca');
      async.elapse(const Duration(milliseconds: 150));
      feed.search('cat ');
      async.elapse(debounce - const Duration(milliseconds: 1));

      expect(held.requests, isEmpty, reason: 'the debounce time did not end');

      async.elapse(const Duration(milliseconds: 1));

      expect(held.requests.map(queryOf), ['cat']);
      expect(feed.query, 'cat');
    });
  });

  test('a new search cancels the search in flight', () {
    fakeAsync((async) {
      feed.search('cats');
      async.elapse(debounce);
      final cats = held.requests.single;

      feed.search('dogs');
      async.elapse(debounce);

      // The cats request stopped while it waited for its reply.
      expect(cats.cancelled, isTrue);
      expect(cats.done, isTrue);
      expect(feed.supersededSearches, 1);

      final dogs = held.pending.single;
      expect(queryOf(dogs), 'dogs');

      // A late reply for cats cannot show: the request is complete.
      cats.json(hitsJson([11], totalHits: 1000));
      dogs.json(hitsJson([21, 22], totalHits: 1000));
      async.elapse(Duration.zero);

      expect(feed.items.map((i) => i.id), [21, 22]);
      expect(feed.query, 'dogs');
      expect(feed.client.meter.cancelled, 1);
    });
  });

  test('the same text again sends no new search', () {
    fakeAsync((async) {
      feed.search('cats');
      async.elapse(debounce);
      held.requests.single.json(hitsJson([1], totalHits: 1000));
      async.elapse(Duration.zero);

      feed.search('cats  ');
      async.elapse(debounce);

      expect(held.requests, hasLength(1));
    });
  });

  test('loadMore gets the next page, one page at a time', () {
    fakeAsync((async) {
      feed.start();
      async.elapse(Duration.zero);
      held.requests.last.json(hitsJson([1, 2], totalHits: 1000));
      async.elapse(Duration.zero);

      feed
        ..loadMore()
        ..loadMore(); // Ignored: a page is in progress.
      async.elapse(Duration.zero);

      expect(held.requests.map(pageOf), [1, 2]);

      // Pixabay can repeat an image on the next page. The feed shows it once.
      held.requests.last.json(hitsJson([2, 3], totalHits: 1000));
      async.elapse(Duration.zero);
      expect(feed.items.map((i) => i.id), [1, 2, 3]);

      feed.loadMore();
      async.elapse(Duration.zero);
      held.requests.last.json(hitsJson([]));
      async.elapse(Duration.zero);

      expect(feed.hasMore, isFalse);
      feed.loadMore();
      async.elapse(Duration.zero);
      expect(held.requests, hasLength(3), reason: 'no page after the last page');
    });
  });

  test('a new search starts again at page 1', () {
    fakeAsync((async) {
      feed.start();
      async.elapse(Duration.zero);
      held.requests.last.json(hitsJson([1], totalHits: 1000));
      async.elapse(Duration.zero);
      feed.loadMore();
      async.elapse(Duration.zero);

      feed.search('owls');
      async.elapse(debounce);

      expect(held.requests[1].cancelled, isTrue, reason: 'page 2 of the old search stops');
      expect(pageOf(held.pending.single), 1);
      expect(feed.items, isEmpty);
    });
  });

  test('a failure stops the paging until retry', () {
    fakeAsync((async) {
      feed.start();
      async.elapse(Duration.zero);
      held.requests.last.reply(const Err(ConnectionFailure('No network.')));
      async.elapse(Duration.zero);
      expect(feed.failure, isNull, reason: 'RetryWire waits, then sends again');

      async.elapse(const Duration(milliseconds: 400));
      expect(held.requests, hasLength(2));
      held.requests.last.reply(const Err(ConnectionFailure('No network.')));
      async.elapse(Duration.zero);

      expect(feed.failure, isA<ConnectionFailure>());
      feed.loadMore();
      async.elapse(Duration.zero);
      expect(held.requests, hasLength(2));

      feed.retry();
      async.elapse(Duration.zero);
      held.requests.last.json(hitsJson([1], totalHits: 1000));
      async.elapse(Duration.zero);

      expect(feed.failure, isNull);
      expect(feed.items.single.id, 1);
    });
  });

  test('dispose cancels the request in flight and the debounce', () {
    fakeAsync((async) {
      feed.start();
      async.elapse(Duration.zero);
      final first = held.requests.single;
      feed.search('later');

      feed.dispose();
      async.elapse(debounce * 2);

      expect(first.cancelled, isTrue);
      expect(held.requests, hasLength(1), reason: 'the debounced search never starts');
    });
  });

  group('rate limit', () {
    /// A 429 reply of Pixabay that asks for a wait of [seconds].
    void rateLimit(HeldRequest request, {int? seconds}) => request.reply(
      Ok(
        DefaultResponse.text(
          status: 429,
          body: '{"data": {"error": "Too Many Requests"}}',
          headers: Headers.of({
            'Content-Type': 'application/json',
            if (seconds != null) ...{
              'X-RateLimit-Limit': '100',
              'X-RateLimit-Remaining': '0',
              'X-RateLimit-Reset': '$seconds',
            },
          }),
        ),
      ),
    );

    test('waits for X-RateLimit-Reset, sends nothing, then tries again by itself', () {
      fakeAsync((async) {
        feed.start();
        async.elapse(Duration.zero);
        rateLimit(held.requests.single, seconds: 10);
        async.elapse(Duration.zero);

        expect(feed.failure, isA<RateLimitFailure>());
        expect(feed.retryAt, isNotNull);

        // While the limit lasts, the feed sends nothing.
        feed
          ..retry()
          ..loadMore();
        async.elapse(const Duration(seconds: 9));
        expect(held.requests, hasLength(1));

        async.elapse(const Duration(seconds: 1));
        expect(held.requests, hasLength(2), reason: 'the automatic retry');
        expect(feed.retryAt, isNull);

        held.requests.last.json(hitsJson([1], totalHits: 1000));
        async.elapse(Duration.zero);
        expect(feed.failure, isNull);
        expect(feed.items.single.id, 1);
      });
    });

    test('with no reset header, waits for rateLimitWait', () {
      fakeAsync((async) {
        feed.start();
        async.elapse(Duration.zero);
        rateLimit(held.requests.single);
        async.elapse(Duration.zero);

        async.elapse(const Duration(seconds: 29));
        expect(held.requests, hasLength(1));
        async.elapse(const Duration(seconds: 1));
        expect(held.requests, hasLength(2));
      });
    });

    test('a new search ends the wait at once', () {
      fakeAsync((async) {
        feed.start();
        async.elapse(Duration.zero);
        // No quota headers: the app cannot know that the window is spent, so
        // the new search goes to Pixabay.
        rateLimit(held.requests.single);
        async.elapse(Duration.zero);

        feed.search('otters');
        async.elapse(debounce);

        expect(feed.retryAt, isNull);
        expect(held.requests.last.request.uri.queryParameters['q'], 'otters');
        // The old wait does not cause a second request later.
        async.elapse(const Duration(seconds: 60));
        expect(held.requests, hasLength(2));
      });
    });
  });
}
