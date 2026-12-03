import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_pixabay/src/pixabay/failures.dart';
import 'package:treble_pixabay/src/pixabay/photos.dart';
import 'package:treble_pixabay/src/pixabay/pixabay_client.dart';
import 'package:treble_pixabay/src/pixabay/wires.dart';

import '../support/fixtures.dart';

/// These tests use Treble's `MkWire`: a mock transport with prepared answers
/// and a record of each request. No network, no server, no HTTP client.
void main() {
  late MkWire mock;
  late DateTime now;
  late PixabayClient client;

  setUp(() {
    mock = MkWire();
    now = DateTime.utc(2026, 12, 3, 9);
    client = PixabayClient(
      transport: mock,
      apiKey: 'my-key',
      perPage: 20,
      retryDelay: const Duration(milliseconds: 1),
      now: () => now,
    );
  });

  group('search', () {
    test('sends the key and the search as query parameters', () async {
      // A verbose client: its VerboseWire writes each request and result to
      // the test output, with the API key hidden. Use it to see what the
      // client sends to the mock.
      client = PixabayClient(
        transport: mock,
        apiKey: 'my-key',
        perPage: 20,
        now: () => now,
        log: (line) => debugPrint('[treble] $line'),
      );
      // The mock also has a verbose log. It writes each answer that the test
      // adds, each query, and why a condition matches or does not match.
      mock.verboseLog = debugPrint;
      mock.next(
        MkAnswer.json(200, hitsJson([1, 2], totalHits: 500)),
        condition: allOf(
          hasRoute(HttpMethod.get, '/api/'),
          hasQuery('key', ['my-key']),
          hasQuery('q', ['red cats']),
          hasQuery('page', ['2']),
          hasQuery('per_page', ['20']),
          hasQuery('safesearch', ['true']),
        ),
      );

      final page = await client.search(query: ' red cats ', page: 2);

      expect(page.valueOrNull?.items.map((p) => p.id), [1, 2]);
      expect(page.valueOrNull?.hasMore, isTrue);
      // The report of the scenario: each answer with its state, and each
      // query with the answer that it got.
      mock.debugPrint(log: debugPrint);
      // The matcher shows the same report if an answer was not used.
      expect(mock, allAnswersUsed);
    });

    test('shows the editors\' choice when the query is empty', () async {
      mock.next(
        MkAnswer.json(200, hitsJson([7])),
        condition: allOf(hasQuery('editors_choice', ['true']), hasQuery('q', isEmpty)),
      );

      expect((await client.search()).valueOrNull?.items.single.id, 7);
      expect(mock, allAnswersUsed);
    });

    test('Pixabay takes 100 characters of search text at most', () async {
      mock.next(MkAnswer.json(200, hitsJson([])));

      await client.search(query: 'a' * 150);

      expect(mock.take().valueOrNull, hasQuery('q', ['a' * 100]));
    });

    test('the last page is the page that reaches totalHits', () async {
      mock
        ..next(MkAnswer.json(200, hitsJson(ids(20), totalHits: 40)), condition: hasQuery('page', ['1']))
        ..next(MkAnswer.json(200, hitsJson(ids(20, from: 21), totalHits: 40)), condition: hasQuery('page', ['2']));

      expect((await client.search(query: 'x')).valueOrNull?.hasMore, isTrue);
      expect((await client.search(query: 'x', page: 2)).valueOrNull?.hasMore, isFalse);
    });

    test('decodes the fields of a hit, and the thumbnail sizes', () async {
      mock.next(MkAnswer.json(200, hitsJson([5])));

      final photo = (await client.search()).valueOrNull!.items.single;

      expect(photo.tags, 'tag5, nature');
      expect(photo.user, 'user5');
      expect(photo.pageUrl, Uri.parse('https://pixabay.com/photos/photo-5/'));
      expect(photo.thumbnail(ThumbnailSize.medium), Uri.parse('https://pixabay.com/get/g5_340.jpg'));
      // The signed addresses do not accept `_960`. The large size is the
      // `largeImageURL`.
      expect(photo.thumbnail(ThumbnailSize.large), Uri.parse('https://pixabay.com/get/l5_1280.jpg'));
    });

    test('with no largeImageURL, the large size is the 640 pixel image', () {
      final photo = Photo.fromJson({...hit(6), 'largeImageURL': null})!;

      expect(photo.thumbnail(ThumbnailSize.large), Uri.parse('https://pixabay.com/get/g6_640.jpg'));
    });

    test('a body that is not a search gives a DecodeFailure', () async {
      mock.next(MkAnswer.json(200, {'unexpected': true}));

      expect((await client.search()).failureOrNull, isA<DecodeFailure>());
    });
  });

  group('cache', () {
    test('keeps each page: a repeat sends nothing', () async {
      mock
        ..next(MkAnswer.json(200, hitsJson([1])), condition: hasQuery('page', ['1']))
        ..next(MkAnswer.json(200, hitsJson([2])), condition: hasQuery('page', ['2']));

      await client.search(query: 'dogs');
      await client.search(query: 'dogs', page: 2);
      final again = await client.search(query: 'dogs');

      expect(again.valueOrNull?.items.single.id, 1);
      expect(mock.queries, 2);
      expect(client.meter.sent, 2);
      expect(client.meter.cacheHits, 1);
    });

    test('forgets a page after 24 hours, as Pixabay asks', () async {
      mock.next(MkAnswer.json(200, hitsJson([1])), count: 2);

      await client.search(query: 'dogs');
      now = now.add(const Duration(hours: 23, minutes: 59));
      await client.search(query: 'dogs');
      expect(mock.queries, 1, reason: 'still in the cache');

      now = now.add(const Duration(minutes: 1));
      await client.search(query: 'dogs');
      expect(mock.queries, 2, reason: 'the cache forgot the page');
    });

    test('ExpiringStore removes the least recently used response when full', () {
      final store = ExpiringStore(maxEntries: 2);
      final response = DefaultResponse(status: 200);
      store
        ..write('a', response)
        ..write('b', response)
        ..read('a')
        ..write('c', response);

      expect(store.read('b'), isNull);
      expect(store.read('a'), same(response));
      expect(store.length, 2);
    });
  });

  group('thumbnails', () {
    final photo = Photo(
      id: 1,
      tags: 'cat',
      user: 'u',
      pageUrl: Uri.parse('https://pixabay.com/photos/abc/'),
      webformatUrl: Uri.parse('https://pixabay.com/get/abc_640.jpg'),
    );

    test('downloads the size of the grid, with no key, and keeps the bytes', () async {
      mock.next(
        MkAnswer(status: 200, body: tinyPng, headers: Headers.of({'Content-Type': 'image/png'})),
        condition: allOf(hasPath('/get/abc_340.jpg'), hasQuery('key', isEmpty)),
      );

      final first = await client.thumbnail(photo);
      final second = await client.thumbnail(photo);

      expect(first.valueOrNull, tinyPng);
      expect(identical(first.valueOrNull, second.valueOrNull), isTrue, reason: 'the cache gives the same bytes');
      expect(mock.queries, 1);
      expect(client.meter.cacheHits, 1);
      expect(mock, allAnswersUsed);
    });

    test('a cancelled token sends nothing', () async {
      mock.next(MkAnswer(status: 200, body: tinyPng));
      final token = CancelToken()..cancel();

      final result = await client.thumbnail(photo, cancelToken: token);

      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(mock.queries, 0);
      expect(mock.unused, 1);
    });

    test('a cancel in flight stops the download', () async {
      final held = HeldWire();
      client = PixabayClient(transport: held.wire, apiKey: 'my-key');
      final token = CancelToken();

      final pending = client.thumbnail(photo, cancelToken: token);
      await pumpEventQueue();
      expect(client.meter.inFlight, 1);
      token.cancel();

      expect((await pending).failureOrNull, isA<CancelledFailure>());
      expect(client.meter.inFlight, 0);
      expect(client.meter.cancelled, 1);
    });

    test('an expired image address gives a PixabayFailure', () async {
      mock.next(MkAnswer.text(404, 'Not Found'));

      expect(
        (await client.thumbnail(photo)).failureOrNull,
        isA<PixabayFailure>().having((f) => f.status, 'status', 404),
      );
    });
  });
}
