import 'dart:async';
import 'dart:math';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

void main() {
  final base = Uri.parse('https://api.test');
  late MkWire mock;
  late Api api;

  setUp(() {
    mock = MkWire();
    api = Api(base: base, wire: mock);
  });

  List<String> sentTokens() => [
    for (final query in mock.takeAll(answer: anything).valueOr(const [])) ...query.headers.values('authorization'),
  ];

  group('TokenAuthWire', () {
    test('adds a Bearer token', () async {
      mock.next(MkAnswer());
      await api.through(TokenAuthWire.decorator(token: () => const Ok('abc'))).get('me');
      expect(sentTokens(), ['Bearer abc']);
    });

    test('sends an API key in a different header with no scheme', () async {
      mock.next(MkAnswer());
      await api
          .through(TokenAuthWire.decorator(token: () => const Ok('key-1'), header: 'X-Api-Key', scheme: ''))
          .get('me');
      final query = mock.take().valueOrNull!;
      expect(query, hasHeader('x-api-key', ['key-1']));
      expect(query, hasHeader('authorization', isEmpty));
    });

    test('keeps a header that the request already has', () async {
      mock.next(MkAnswer());
      var calls = 0;
      await api
          .through(
            TokenAuthWire.decorator(
              token: () {
                calls++;
                return const Ok('abc');
              },
            ),
          )
          .get('me', headers: Headers.of({'Authorization': 'Basic xyz'}));
      expect(sentTokens(), ['Basic xyz']);
      expect(calls, 0);
    });

    test('gives the failure of the token function and sends nothing', () async {
      final result = await api
          .through(TokenAuthWire.decorator(token: () => const Err(AuthFailure('No login.'))))
          .get('me');
      expect(result.failureOrNull, isA<AuthFailure>());
      expect(mock.queries, 0);
    });

    test('refreshes the token after a 401 and sends again one time', () async {
      mock
        ..next(MkAnswer(status: 401), condition: hasHeader('authorization', ['Bearer old']))
        ..next(MkAnswer.text(200, 'me'), condition: hasHeader('authorization', ['Bearer new']));
      String? refused;
      final result = await api
          .through(
            TokenAuthWire.decorator(
              token: () => const Ok('old'),
              refresh: (stale) {
                refused = stale;
                return const Ok('new');
              },
            ),
          )
          .get('me');
      expect(result.valueOrNull?.text.valueOrNull, 'me');
      expect(refused, 'old');
      expect(sentTokens(), ['Bearer old', 'Bearer new']);
    });

    test('returns the second 401 and does not refresh again', () async {
      mock.next(MkAnswer(status: 401), count: 5);
      var refreshes = 0;
      final result = await api
          .through(
            TokenAuthWire.decorator(
              token: () => const Ok('old'),
              refresh: (_) {
                refreshes++;
                return const Ok('new');
              },
            ),
          )
          .get('me');
      expect(result.valueOrNull?.status, 401);
      expect(refreshes, 1);
      expect(mock.queries, 2);
    });

    test('returns the 401 without a refresh function', () async {
      mock.next(MkAnswer(status: 401), count: 2);
      final result = await api.through(TokenAuthWire.decorator(token: () => const Ok('old'))).get('me');
      expect(result.valueOrNull?.status, 401);
      expect(mock.queries, 1);
    });

    test('gives the failure of the refresh function', () async {
      mock.next(MkAnswer(status: 401));
      final result = await api
          .through(
            TokenAuthWire.decorator(
              token: () => const Ok('old'),
              refresh: (_) => const Err(AuthFailure('The session ended.')),
            ),
          )
          .get('me');
      expect(result.failureOrNull?.message, 'The session ended.');
    });

    test('does not send again a body that is not repeatable', () async {
      mock.next(MkAnswer(status: 401), count: 2);
      final result = await api
          .through(TokenAuthWire.decorator(token: () => const Ok('old'), refresh: (_) => const Ok('new')))
          .post('upload', body: StreamBody(Stream.value([1, 2])));
      expect(result.valueOrNull?.status, 401);
      expect(mock.queries, 1);
    });

    test('TokenAuthWire gives the failure for a 401 after clear', () async {
      var fetches = 0;
      final cache = TokenCache(fetch: () => Ok('t${++fetches}'));
      final gate = Completer<void>();
      final mock = FakeWire.handler((request) async {
        await gate.future;
        return Ok(DefaultResponse(status: 401));
      });
      final pending = Request(
        uri: base,
        wire: mock,
      ).through(TokenAuthWire.decorator(token: cache.token, refresh: cache.refresh)).fetch();
      await Future<void>.delayed(Duration.zero);
      cache.clear();
      await cache.token();
      gate.complete();
      expect((await pending).failureOrNull, isA<AuthFailure>());
    });

    test('an inner token wire does not add its token to a different origin', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
          condition: hasPath('/a'),
        )
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': 'https://api.test/b'})), condition: hasPath('/x'))
        ..next(MkAnswer());
      await Api(base: base, wire: mock)
          .through(TokenAuthWire.decorator(token: () => const Ok('secret')))
          .through(AutoRedirectingWire.decorator())
          .get('a');
      final queries = mock.takeAll(answer: anything).valueOrNull!;
      expect(queries.map((q) => q.headers.first('authorization')), ['Bearer secret', null, 'Bearer secret']);
      expect(queries[1].uri.host, 'other.test');
    });
  });

  group('TokenCache', () {
    test('fetches one time and keeps the token', () async {
      var fetches = 0;
      final cache = TokenCache(
        fetch: () {
          fetches++;
          return Ok('t$fetches');
        },
      );
      expect((await cache.token()).valueOrNull, 't1');
      expect((await cache.token()).valueOrNull, 't1');
      expect(fetches, 1);
      cache.clear();
      expect((await cache.token()).valueOrNull, 't2');
    });

    test('parallel requests share one fetch', () async {
      var fetches = 0;
      final gate = Completer<void>();
      final cache = TokenCache(
        fetch: () async {
          fetches++;
          await gate.future;
          return Ok('t$fetches');
        },
      );
      final pending = [for (var i = 0; i < 5; i++) cache.token()];
      gate.complete();
      final tokens = await Future.wait(pending);
      expect(tokens.map((t) => t.valueOrNull), everyElement('t1'));
      expect(fetches, 1);
    });

    test('refresh replaces only the stale token', () async {
      var fetches = 0;
      final cache = TokenCache(fetch: () => Ok('t${++fetches}'));
      await cache.token();
      expect((await cache.refresh('t1')).valueOrNull, 't2');
      expect((await cache.refresh('t1')).valueOrNull, 't2');
      expect(fetches, 2);
    });

    test('gives an AuthFailure if fetch throws, and tries again next time', () async {
      var fail = true;
      final cache = TokenCache(
        fetch: () {
          if (fail) throw StateError('offline');
          return const Ok('t');
        },
      );
      expect((await cache.token()).failureOrNull, isA<AuthFailure>());
      fail = false;
      expect((await cache.token()).valueOrNull, 't');
    });

    test('parallel 401 replies cause one refresh', () async {
      var fetches = 0;
      final cache = TokenCache(
        fetch: () async {
          fetches++;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return Ok('t$fetches');
        },
      );
      mock
        ..next(MkAnswer(status: 401), condition: hasHeader('authorization', ['Bearer t1']), count: 3)
        ..next(MkAnswer.text(200, 'ok'), condition: hasHeader('authorization', ['Bearer t2']), count: 3);
      final secured = api.through(TokenAuthWire.decorator(token: cache.token, refresh: cache.refresh));
      final results = await Future.wait([for (var i = 0; i < 3; i++) secured.get('me')]);
      expect(results.map((r) => r.valueOrNull?.status), everyElement(200));
      expect(fetches, 2);
      expect(mock.unused, 0);
    });

    test('a refresh of a token from before clear gives an AuthFailure', () async {
      var fetches = 0;
      final cache = TokenCache(fetch: () => Ok('t${++fetches}'));
      final old = (await cache.token()).valueOrNull!;
      cache.clear();
      expect((await cache.token()).valueOrNull, 't2');
      expect((await cache.refresh(old)).failureOrNull, isA<AuthFailure>());
      expect((await cache.refresh('t2')).valueOrNull, 't3');
    });

    test('a token of a fetch that ended after clear cannot get the new token', () async {
      final gate = Completer<void>();
      var fetches = 0;
      final cache = TokenCache(
        fetch: () async {
          final n = ++fetches;
          if (n == 1) await gate.future;
          return Ok('t$n');
        },
      );
      final early = cache.token();
      cache.clear();
      expect((await cache.token()).valueOrNull, 't2');
      gate.complete();
      final old = (await early).valueOrNull!;
      expect((await cache.refresh(old)).failureOrNull, isA<AuthFailure>());
    });

    test('a TokenCache fetch does not run in the zone of the request', () async {
      final key = Object();
      Object? seen = 'not run';
      final cache = TokenCache(
        fetch: () {
          seen = Zone.current[key];
          return const Ok('t');
        },
      );
      await runZoned(cache.token, zoneValues: {key: 'request zone'});
      expect(seen, isNull);
    });

    test('a TokenCache fetch that throws gives an AuthFailure', () async {
      final cache = TokenCache(fetch: () async => throw StateError('down'));
      expect((await cache.token()).failureOrNull, isA<AuthFailure>());
    });
  });

  group('TokenCache concurrency', () {
    test('a fetch that started before clear does not keep its token', () async {
      final gate = Completer<void>();
      var fetches = 0;
      final cache = TokenCache(
        fetch: () async {
          final n = ++fetches;
          if (n == 1) await gate.future;
          return Ok('t$n');
        },
      );
      final early = cache.token();
      cache.clear();
      final late = cache.token();
      gate.complete();
      expect((await early).valueOrNull, 't1');
      expect((await late).valueOrNull, 't2');
      expect(fetches, 2);
      expect((await cache.token()).valueOrNull, 't2');
    });

    test('a call after clear starts a new fetch and does not wait for the old one', () async {
      final never = Completer<void>();
      var fetches = 0;
      final cache = TokenCache(
        fetch: () async {
          final n = ++fetches;
          if (n == 1) await never.future;
          return Ok('t$n');
        },
      );
      unawaited(cache.token());
      cache.clear();
      expect((await cache.token()).valueOrNull, 't2');
    });

    test('a fetch that uses the same cache gets a failure and does not wait for itself', () async {
      late TokenCache cache;
      cache = TokenCache(
        fetch: () async => switch (await cache.token()) {
          Ok(:final value) => Ok(value),
          Err(:final failure) => Err(failure),
        },
      );
      final result = await cache.token().timeout(const Duration(seconds: 2));
      expect(result.failureOrNull?.message, contains('cannot use the same cache'));
    });

    test('a fetch that takes too long gives a failure, and the next call fetches again', () async {
      var fetches = 0;
      final cache = TokenCache(
        timeout: const Duration(milliseconds: 50),
        fetch: () async {
          if (++fetches == 1) await Completer<void>().future;
          return const Ok('t');
        },
      );
      expect((await cache.token()).failureOrNull, isA<AuthFailure>());
      expect((await cache.token()).valueOrNull, 't');
      expect(fetches, 2);
    });

    test('a narrow future type does not break the time limit', () async {
      final cache = TokenCache(
        timeout: const Duration(milliseconds: 20),
        fetch: () => Completer<Ok<String>>().future,
      );
      expect((await cache.token()).failureOrNull?.message, 'The token fetch took too long.');
    });

    test('random interleavings of token, refresh, and clear stay consistent', () async {
      final random = Random(42);
      var fetches = 0;
      final cache = TokenCache(
        fetch: () async {
          final n = ++fetches;
          for (var i = random.nextInt(3); i > 0; i--) {
            await Future<void>.delayed(Duration.zero);
          }
          return Ok('t$n');
        },
      );
      var refreshes = 0;
      var clears = 0;
      final work = <Future<void>>[];
      for (var i = 0; i < 300; i++) {
        switch (random.nextInt(10)) {
          case 0:
            cache.clear();
            clears++;
          case < 4:
            work.add(
              cache.token().then((first) async {
                refreshes++;
                final next = await cache.refresh(first.valueOrNull!);
                expect(next.valueOrNull, isNot(first.valueOrNull));
              }),
            );
          default:
            work.add(cache.token().then((r) => expect(r.isOk, isTrue)));
        }
        if (random.nextBool()) await Future<void>.delayed(Duration.zero);
      }
      await Future.wait(work).timeout(const Duration(seconds: 5));
      expect(fetches, lessThanOrEqualTo(refreshes + clears + 1));
      final last = (await cache.token()).valueOrNull;
      expect(last, 't$fetches');
    });
  });
}
