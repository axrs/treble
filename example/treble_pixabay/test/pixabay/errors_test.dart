import 'package:flutter_test/flutter_test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_pixabay/src/pixabay/failures.dart';
import 'package:treble_pixabay/src/pixabay/faults.dart';
import 'package:treble_pixabay/src/pixabay/photos.dart';
import 'package:treble_pixabay/src/pixabay/pixabay_client.dart';

import '../support/fixtures.dart';

/// The failure pathways: each status of Pixabay becomes a typed failure, the
/// app obeys the rate limit before Pixabay must refuse, and RetryWire sends
/// again only what can pass.
void main() {
  late MkWire mock;
  late DateTime now;
  late PixabayClient client;

  /// The rate limit headers of Pixabay.
  Headers limits({required int remaining, int reset = 30, String type = 'application/json'}) => Headers.of({
    'Content-Type': type,
    'X-RateLimit-Limit': '100',
    'X-RateLimit-Remaining': '$remaining',
    'X-RateLimit-Reset': '$reset',
  });

  MkAnswer page(List<int> ids, {required int remaining, int reset = 30}) => MkAnswer.json(200, hitsJson(ids)).copyWith(
    headers: limits(remaining: remaining, reset: reset),
  );

  setUp(() {
    mock = MkWire();
    now = DateTime.utc(2026, 12, 3, 9);
    client = PixabayClient(
      transport: mock,
      apiKey: 'my-key',
      retryDelay: const Duration(milliseconds: 1),
      now: () => now,
    );
  });

  group('rate limit', () {
    test('a 429 gives a RateLimitFailure with the wait from X-RateLimit-Reset', () async {
      mock.next(
        MkAnswer.text(
          429,
          'API rate limit exceeded',
        ).copyWith(headers: limits(remaining: 0, reset: 42, type: 'text/plain')),
      );

      final result = await client.search(query: 'cats');

      expect(
        result.failureOrNull,
        isA<RateLimitFailure>()
            .having((f) => f.retryAfter, 'retryAfter', const Duration(seconds: 42))
            .having((f) => f.limit, 'limit', 100)
            .having((f) => f.remaining, 'remaining', 0)
            .having((f) => f.local, 'local', isFalse)
            .having((f) => f.message, 'message', contains('API rate limit exceeded')),
      );
    });

    test('RetryWire does not send a 429 again, and the cache does not keep it', () async {
      mock.next(MkAnswer.text(429, 'API rate limit exceeded'), count: 2);

      await client.search(query: 'cats');
      await client.search(query: 'cats');

      expect(mock.queries, 2);
      expect(client.meter.cacheHits, 0);
    });

    test('when no request is left, the app holds the next one back until the reset', () async {
      mock
        ..next(page([1], remaining: 0, reset: 30), condition: hasQuery('q', ['a']))
        ..next(page([2], remaining: 99, reset: 60), condition: hasQuery('q', ['b']));

      await client.search(query: 'a');
      final held = await client.search(query: 'b');

      expect(
        held.failureOrNull,
        isA<RateLimitFailure>()
            .having((f) => f.local, 'local', isTrue)
            .having((f) => f.retryAfter, 'retryAfter', const Duration(seconds: 30)),
      );
      expect(mock.queries, 1, reason: 'Pixabay got nothing');
      expect(client.meter.heldBack, 1);

      // A page that the cache has still shows.
      expect((await client.search(query: 'a')).isOk, isTrue);

      // After the reset, the requests go again.
      now = now.add(const Duration(seconds: 30));
      expect((await client.search(query: 'b')).valueOrNull?.items.single.id, 2);
      expect(client.rateLimit.last?.remaining, 99);
    });

    test('the meter shows the requests left in the window', () async {
      mock.next(page([1], remaining: 87));

      await client.search();
      await pumpEventQueue();

      expect(client.meter.quotaRemaining, 87);
    });

    test('RateLimitFailure.of prefers Retry-After', () {
      final response = DefaultResponse.text(
        status: 429,
        body: '',
        headers: Headers.of({
          'Retry-After': '5',
          'X-RateLimit-Limit': '100',
          'X-RateLimit-Remaining': '0',
          'X-RateLimit-Reset': '50',
        }),
      );

      expect(RateLimitFailure.of(response).retryAfter, const Duration(seconds: 5));
    });
  });

  group('other refusals', () {
    test('a 400 about the key gives an ApiKeyFailure', () async {
      mock.next(MkAnswer.text(400, '[ERROR 400] "key" is wrong or missing.'));

      expect(
        (await client.search()).failureOrNull,
        isA<ApiKeyFailure>().having((f) => f.message, 'message', contains('"key" is wrong')),
      );
      expect(mock.queries, 1, reason: 'a 400 is not sent again');
    });

    test('a different 400 gives a PixabayFailure', () async {
      mock.next(MkAnswer.text(400, '[ERROR 400] page is out of valid range.'));

      final failure = (await client.search(page: 99)).failureOrNull;

      expect(failure, isA<PixabayFailure>().having((f) => f.message, 'message', contains('out of valid range')));
      expect(failure, isNot(isA<ApiKeyFailure>()));
    });

    test('a 5xx is sent again, and then gives a retryable PixabayFailure', () async {
      mock.next(MkAnswer.text(503, 'Service Unavailable'), count: 2);

      final failure = (await client.search()).failureOrNull;

      expect(failure, isA<PixabayFailure>().having((f) => f.retryable, 'retryable', isTrue));
      expect(mock.queries, 2);
      expect(mock, allAnswersUsed);
    });

    test('a failure of the network is sent again, and then given to the caller', () async {
      var calls = 0;
      client = PixabayClient(
        transport: FakeWire.handler((_) {
          calls++;
          return const Err(ConnectionFailure('No route to host.'));
        }),
        apiKey: 'my-key',
        retryDelay: const Duration(milliseconds: 1),
      );

      expect((await client.search()).failureOrNull, isA<ConnectionFailure>());
      expect(calls, 2);
      expect(client.meter.failed, 2);
    });
  });

  group('retryWhen', () {
    Result<Response> status(int code) => Ok(DefaultResponse(status: code));

    test('sends again a 5xx and a retryable failure only', () {
      expect(PixabayClient.retryWhen(status(503)), isTrue);
      expect(PixabayClient.retryWhen(status(429)), isFalse);
      expect(PixabayClient.retryWhen(status(400)), isFalse);
      expect(PixabayClient.retryWhen(status(200)), isFalse);
      expect(PixabayClient.retryWhen(const Err(TimeoutFailure('slow'))), isTrue);
      expect(PixabayClient.retryWhen(const Err(CancelledFailure())), isFalse);
    });
  });

  group('VerboseWire log', () {
    test('logs each request and result, with the API key hidden', () async {
      final lines = <String>[];
      client = PixabayClient(transport: mock, apiKey: 'secret-api-key', log: lines.add);
      mock.next(MkAnswer.json(200, hitsJson([1])));

      await client.search(query: 'cats');

      final log = lines.join('\n');
      expect(log, contains('pixabay.com/api/'));
      expect(log, contains('q=cats'));
      expect(log, contains('200'));
      expect(log, contains('<hidden>'));
      expect(log, isNot(contains('secret-api-key')));
    });

    test('with no log function, the client works', () async {
      mock.next(MkAnswer.json(200, hitsJson([1])));

      expect((await client.search()).isOk, isTrue);
    });
  });

  group('FaultWire (the debug menu)', () {
    late FaultInjector faults;

    setUp(() {
      faults = FaultInjector();
      client = PixabayClient(
        transport: mock,
        apiKey: 'my-key',
        retryDelay: const Duration(milliseconds: 1),
        now: () => now,
        faults: faults,
      );
    });

    test('each fault gives its failure, and the network gets nothing', () async {
      final expected = {
        Fault.rateLimit: isA<RateLimitFailure>().having((f) => f.retryAfter, 'retryAfter', const Duration(seconds: 15)),
        Fault.offline: isA<ConnectionFailure>(),
        Fault.timeout: isA<TimeoutFailure>(),
        Fault.badKey: isA<ApiKeyFailure>(),
      };
      for (final MapEntry(key: fault, value: matcher) in expected.entries) {
        faults.arm(fault);
        expect((await client.search(query: fault.name)).failureOrNull, matcher, reason: fault.label);
        // The simulated 429 says that no request is left. Wait for the reset.
        now = now.add(const Duration(seconds: 15));
      }
      expect(mock.queries, 0);
    });

    test('a server error recovers: RetryWire sends again and gets the page', () async {
      mock.next(MkAnswer.json(200, hitsJson([1])));
      faults.arm(Fault.serverError);

      expect((await client.search()).valueOrNull?.items.single.id, 1);
      expect(client.meter.sent, 2);
      expect(mock.queries, 1);
    });

    test('a spent quota holds back the next request', () async {
      mock.next(MkAnswer.json(200, hitsJson([1])));
      faults.arm(Fault.quotaSpent);

      expect((await client.search(query: 'a')).isOk, isTrue);
      final next = await client.search(query: 'b');

      expect(next.failureOrNull, isA<RateLimitFailure>().having((f) => f.local, 'local', isTrue));
      expect(mock.queries, 1);
    });

    test('a fault does not change the image requests', () async {
      mock.next(MkAnswer(status: 200, body: tinyPng));
      faults.arm(Fault.offline);

      final photo = Photo(
        id: 1,
        tags: 't',
        user: 'u',
        pageUrl: Uri.parse('https://pixabay.com/photos/1/'),
        webformatUrl: Uri.parse('https://pixabay.com/get/g1_640.jpg'),
      );
      expect((await client.thumbnail(photo)).isOk, isTrue);
    });
  });
}
