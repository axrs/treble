import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/src/io/fc_cache.dart' show fcDefaultPath;
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test');

  late MkServerContainer container;

  setUp(() => container = MkServerContainer());
  tearDown(() => container.stop());

  Future<Uri> start() async => (await container.start()).valueOrNull!;

  Future<String?> body(Request request) async => (await request.fetch()).valueOrNull?.text.valueOrNull;

  group('CookieOptimizingWire', () {
    test('puts all cookies into one header', () async {
      container.next(MkAnswer());
      await Request(
        uri: await start(),
        headers: const Headers.empty()
            .add('Cookie', 'alpha=boom1')
            .add('Cookie', 'beta=some; gamma=')
            .add('cookie', 'alpha=boom5')
            .add('Accept', 'text/plain'),
        wire: const HttpWire(),
      ).through(CookieOptimizingWire.new).fetch();
      final query = container.take().valueOrNull!;
      expect(query.headers.values('Cookie'), ['beta=some; alpha=boom5']);
      expect(query, hasHeader('Accept', ['text/plain']));
    });

    test('sends no cookie header when all cookies are empty', () async {
      container.next(MkAnswer());
      await Request(
        uri: await start(),
        headers: Headers.of({'Cookie': 'alpha='}),
        wire: const HttpWire(),
      ).through(CookieOptimizingWire.new).fetch();
      expect(container.take().valueOrNull, hasHeader('Cookie', isEmpty));
    });

    test('CookieOptimizingWire keeps a cookie that has only a name', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: base,
        headers: const Headers.empty().add('Cookie', 'flag; a=1;').add('Cookie', 'b=; a=2'),
        wire: mock,
      ).through(CookieOptimizingWire.new).fetch();
      expect(mock.take().valueOrNull?.headers.values('cookie'), ['flag; a=2']);
    });
  });

  group('CachingWire', () {
    test('uses a kept response for an equal GET request', () async {
      container.next(MkAnswer.text(200, 'first'));
      final store = MemoryResponseStore();
      final request = Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => CachingWire(origin, store: store));
      expect(await body(request), 'first');
      expect(await body(request), 'first');
      expect(container.queries, 1);
      expect(store.length, 1);
    });

    test('does not keep other methods or different requests', () async {
      container
        ..next(MkAnswer.text(200, 'a'))
        ..next(MkAnswer.text(200, 'b'))
        ..next(MkAnswer.text(200, 'c'))
        ..next(MkAnswer.text(200, 'd'));
      final store = MemoryResponseStore();
      final get = Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => CachingWire(origin, store: store));
      final post = get.copyWith(method: HttpMethod.post);
      expect(await body(post), 'a');
      expect(await body(post), 'b');
      expect(await body(get), 'c');
      expect(
        await body(get.copyWith(headers: Headers.of({'Accept': 'x/y'}))),
        'd',
      );
      expect(container.queries, 4);
    });

    test(
      'a request that matches the flush pattern empties the store',
      () async {
        container
          ..next(MkAnswer.text(200, 'old'))
          ..next(MkAnswer())
          ..next(MkAnswer.text(200, 'new'));
        final store = MemoryResponseStore();
        final get = Request(uri: await start(), wire: const HttpWire()).through(
          (origin) => CachingWire(origin, flush: RegExp('flush'), store: store),
        );
        expect(await body(get), 'old');
        await get.copyWith(uri: get.uri.appendPath('flush'), method: HttpMethod.post).fetch();
        expect(await body(get), 'new');
      },
    );

    test('does not keep a failure', () async {
      final store = MemoryResponseStore();
      final token = CancelToken()..cancel();
      await Request(
        uri: Uri.parse('http://localhost/'),
        wire: const FakeWire(),
        cancelToken: token,
      ).through((origin) => CachingWire(origin, store: store)).fetch();
      expect(store.length, 0);
    });

    test('each wire has its own store by default', () async {
      container
        ..next(MkAnswer.text(200, 'one'))
        ..next(MkAnswer.text(200, 'two'));
      final home = await start();
      final first = CachingWire(const HttpWire());
      final second = CachingWire(const HttpWire());
      expect(first.store, isNot(same(second.store)));
      expect(await body(Request(uri: home, wire: first)), 'one');
      expect(await body(Request(uri: home, wire: first)), 'one');
      expect(await body(Request(uri: home, wire: second)), 'two');
    });

    test('does not give the cookie of one caller to the later callers', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(headers: Headers.of({'Set-Cookie': 'session=one', 'X-Kept': 'yes'}), body: utf8.encode('page')),
        );
      final caching = CachingWire.decorator();
      Request request() => Request(uri: base, wire: mock).through(caching);
      final first = (await request().fetch()).valueOrNull!;
      final second = (await request().fetch()).valueOrNull!;
      expect(first.headers.values('set-cookie'), ['session=one']);
      expect(second.headers.values('set-cookie'), isEmpty);
      expect(second.headers.values('x-kept'), ['yes']);
      expect(second.text.valueOrNull, 'page');
      expect(mock.queries, 1);
    });

    test('does not keep a response with Cache-Control: no-store', () async {
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Cache-Control': 'private, NO-STORE'}), body: utf8.encode('one')))
        ..next(MkAnswer.text(200, 'two'));
      final caching = CachingWire.decorator();
      Request request() => Request(uri: base, wire: mock).through(caching);
      expect(await body(request()), 'one');
      expect(await body(request()), 'two');
      expect(await body(request()), 'two');
      expect(mock.queries, 2);
    });

    test('CachingWire does not keep a failure', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 503))
        ..next(MkAnswer.text(200, 'fresh'));
      final api = Api(base: base, wire: mock).through(CachingWire.decorator());
      expect((await api.get('x')).valueOrNull?.status, 503);
      expect((await api.get('x')).valueOrNull?.text.valueOrNull, 'fresh');
      expect((await api.get('x')).valueOrNull?.text.valueOrNull, 'fresh');
      expect(mock.queries, 2);
    });

    test('a caching wire gives a CancelledFailure for a cancelled request', () async {
      final mock = MkWire()..next(MkAnswer.text(200, 'kept'));
      final api = Api(base: base, wire: mock).through(CachingWire.decorator());
      await api.get('x');
      final token = CancelToken()..cancel();
      expect((await api.get('x', cancelToken: token)).failureOrNull, isA<CancelledFailure>());
    });

    test('the cache key ignores the letter case and the sequence of header names', () async {
      var calls = 0;
      final wire = FakeWire.handler((_) {
        calls++;
        return Ok(DefaultResponse(status: 200));
      });
      final caching = CachingWire.decorator();
      Future<void> get(Headers headers) => Request(uri: base, wire: wire, headers: headers).through(caching).fetch();
      await get(Headers.of({'Accept': 'x', 'X-A': '1'}));
      await get(Headers.of({'x-a': '1', 'accept': 'x'}));
      expect(calls, 1);
      await get(Headers.of({'Accept': 'y'}));
      expect(calls, 2);
    });
  });

  group('ETagCachingWire and session data', () {
    test('does not keep a cookie, and drops the kept version for no-store', () async {
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'ETag': '"1"', 'Set-Cookie': 'session=one'}), body: utf8.encode('v1')))
        ..next(MkAnswer(status: 304, headers: Headers.of({'ETag': '"1"'})))
        ..next(MkAnswer(headers: Headers.of({'ETag': '"2"', 'Cache-Control': 'no-store'}), body: utf8.encode('v2')))
        ..next(MkAnswer.text(200, 'v3'));
      final caching = ETagCachingWire.decorator();
      Request request() => Request(uri: base, wire: mock).through(caching);
      expect((await request().fetch()).valueOrNull?.headers.values('set-cookie'), ['session=one']);
      final again = (await request().fetch()).valueOrNull!;
      expect(again.text.valueOrNull, 'v1');
      expect(again.headers.values('set-cookie'), isEmpty);
      expect(await body(request()), 'v2');
      expect(await body(request()), 'v3');
      final queries = mock.takeAll(answer: anything).valueOrNull!;
      expect(queries.last.headers.values('if-none-match'), isEmpty);
    });
  });

  for (final (name, version, condition, make) in [
    (
      'ETagCachingWire',
      'ETag',
      'If-None-Match',
      (Wire origin, ResponseStore? store) => ETagCachingWire(origin, store: store) as HeaderBasedCachingWire,
    ),
    (
      'LastModifiedCachingWire',
      'Last-Modified',
      'If-Modified-Since',
      (Wire origin, ResponseStore? store) => LastModifiedCachingWire(origin, store: store) as HeaderBasedCachingWire,
    ),
  ]) {
    group(name, () {
      const mark = 'Wed, 15 Nov 1995 04:58:08 GMT';
      MkAnswer versioned(String text) => MkAnswer.text(
        200,
        text,
      ).copyWith(headers: Headers.of({version: mark}));

      test('uses the kept response when the server replies 304', () async {
        container
          ..next(versioned('Test body'))
          ..next(MkAnswer(status: 304, reason: 'Not Modified'));
        final store = MemoryResponseStore();
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => make(origin, store));
        expect(await body(request), 'Test body');
        final second = (await request.fetch()).valueOrNull!;
        expect(second.status, 200);
        expect(second.text.valueOrNull, 'Test body');
        expect(container.take().valueOrNull, hasHeader(condition, isEmpty));
        expect(container.take().valueOrNull, hasHeader(condition, [mark]));
      });

      test('keeps the new response when the content changed', () async {
        container
          ..next(versioned('Body 1'))
          ..next(versioned('Body 2'))
          ..next(MkAnswer(status: 304));
        final store = MemoryResponseStore();
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => make(origin, store));
        expect(await body(request), 'Body 1');
        expect(await body(request), 'Body 2');
        expect(await body(request), 'Body 2');
        expect(container.queries, 3);
      });

      test('removes the kept response when the version is gone', () async {
        container
          ..next(versioned('Body'))
          ..next(MkAnswer.text(200, 'Plain'))
          ..next(MkAnswer.text(200, 'Again'));
        final store = MemoryResponseStore();
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => make(origin, store));
        await request.fetch();
        expect(await body(request), 'Plain');
        expect(store.length, 0);
        await request.fetch();
        container
          ..take()
          ..take();
        expect(container.take().valueOrNull, hasHeader(condition, isEmpty));
      });

      test('does not change other methods or conditional requests', () async {
        container.next(versioned('x'), count: 2);
        final store = MemoryResponseStore();
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => make(origin, store));
        await request.copyWith(method: HttpMethod.post).fetch();
        await request.copyWith(headers: Headers.of({condition: 'mine'})).fetch();
        expect(store.length, 0);
        container.take();
        expect(container.take().valueOrNull, hasHeader(condition, ['mine']));
      });

      test('the stores do not leak between wire instances', () async {
        container.next(versioned('x'), count: 2);
        final home = await start();
        final first = make(const HttpWire(), null);
        final second = make(const HttpWire(), null);
        await Request(uri: home, wire: first).fetch();
        await Request(uri: home, wire: second).fetch();
        expect(first.store, isNot(same(second.store)));
        container.take();
        expect(container.take().valueOrNull, hasHeader(condition, isEmpty));
      });
    });
  }

  group('FcWire', () {
    late Directory directory;
    late FcCache cache;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('treble-fc-test');
      cache = FcCache(path: directory.path);
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test('does not keep a response with Cache-Control: no-store', () async {
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Cache-Control': 'no-store'}), body: utf8.encode('one')))
        ..next(MkAnswer.text(200, 'two'));
      Request request() => Request(uri: base, wire: mock).through(FcWire.decorator(cache: cache));
      expect(await body(request()), 'one');
      expect(await body(request()), 'two');
      expect(await body(request()), 'two');
      expect(mock.queries, 2);
    });

    test('keeps a body in a file and uses it again', () async {
      container.next(MkAnswer.text(200, 'from server'));
      final request = Request(
        uri: (await start()).appendPath('a/b').queryParam('q', '*?'),
        wire: const HttpWire(),
      ).through((origin) => FcWire(origin, cache: cache));
      expect(await body(request), 'from server');
      expect(await body(request), 'from server');
      expect(container.queries, 1);
      expect(directory.listSync(), hasLength(1));
    });

    test(
      'does not keep a response that is not 200, or other methods',
      () async {
        container
          ..next(MkAnswer.text(404, 'absent'))
          ..next(MkAnswer.text(200, 'posted'))
          ..next(MkAnswer.text(200, 'present'));
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => FcWire(origin, cache: cache));
        expect(await body(request), 'absent');
        expect(await body(request.copyWith(method: HttpMethod.post)), 'posted');
        expect(await body(request), 'present');
      },
    );

    test(
      'a request that matches the flush pattern empties the cache',
      () async {
        container
          ..next(MkAnswer.text(200, 'old'))
          ..next(MkAnswer())
          ..next(MkAnswer.text(200, 'new'));
        final get = Request(uri: await start(), wire: const HttpWire()).through(
          (origin) => FcWire(origin, flush: RegExp('flush'), cache: cache),
        );
        expect(await body(get), 'old');
        await get.copyWith(uri: get.uri.appendPath('flush'), method: HttpMethod.post).fetch();
        expect(await body(get), 'new');
      },
    );

    test('wires with their own FcCache of one directory share the flush', () async {
      // The origin reads the data when the GET arrives, and replies later.
      var version = 1;
      Completer<void>? gate;
      final origin = FakeWire.handler((request) async {
        if (request.method == HttpMethod.post) {
          version++;
          return Ok(DefaultResponse(status: 204));
        }
        final seen = version;
        await gate?.future;
        return Ok(DefaultResponse.text(status: 200, body: 'v$seen'));
      });
      Request request(HttpMethod method, {Pattern? flush}) => Request(
        uri: Uri.parse('https://api.test/item'),
        method: method,
        // Each wire makes its own cache, as FcWire() with no cache does.
        wire: FcWire(
          origin,
          flush: flush,
          cache: FcCache(path: directory.path),
        ),
      );
      gate = Completer<void>();
      final slow = request(HttpMethod.get).fetch();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await request(HttpMethod.post, flush: RegExp('item')).fetch();
      gate.complete();
      gate = null;
      expect((await slow).valueOrNull?.text.valueOrNull, 'v1');
      // The old reply of the slow GET is not kept after the flush.
      expect((await request(HttpMethod.get).fetch()).valueOrNull?.text.valueOrNull, 'v2');
    });

    test('FcCache reads, writes, and invalidates', () async {
      expect(await cache.read('x'), isNull);
      expect(await cache.write('x', [1, 2]), isTrue);
      expect(await cache.read('x'), [1, 2]);
      expect(await cache.remove('x'), isTrue);
      expect(await cache.read('x'), isNull);
      expect(await cache.write('x', [1, 2]), isTrue);
      expect(await cache.invalidate(), isTrue);
      expect(await cache.read('x'), isNull);
      expect(FcCache().directory.path, contains('treble-fc-cache'));
    });

    test('keeps bodies apart for users that differ only by user information', () async {
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'alice'))
        ..next(MkAnswer.text(200, 'bob'));
      Future<String?> get(String info) async => (await Request(
        uri: Uri.parse('https://$info@api.test/me'),
        wire: mock,
      ).through(BasicAuthWire.new).through(FcWire.decorator(cache: cache)).fetch()).valueOrNull?.text.valueOrNull;
      expect(await get('alice:pw1'), 'alice');
      expect(await get('bob:pw2'), 'bob');
      expect(await get('alice:pw1'), 'alice');
      expect(mock.queries, 2);
      final names = directory.listSync().map((f) => f.uri.pathSegments.last);
      expect(names.any((name) => name.contains('pw')), isFalse);
    });

    test('a kept response has the headers of the response', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(
            headers: Headers.of({'Content-Type': 'text/plain; charset=iso-8859-1', 'ETag': '"7"'}),
            body: latin1.encode('café'),
          ),
        );
      final request = Request(uri: base, wire: mock).through(FcWire.decorator(cache: cache));
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'café');
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.text.valueOrNull, 'café');
      expect(hit.headers.first('etag'), '"7"');
      expect(mock.queries, 1);
    });

    test('reads a file of an earlier version as a body with no headers', () async {
      final request = Request(uri: base, wire: MkWire()).through(FcWire.decorator(cache: cache));
      await cache.write('${request.uri}\n', utf8.encode('old body'));
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.text.valueOrNull, 'old body');
      expect(hit.headers.isEmpty, isTrue);
    });

    test('FcWire does not write Set-Cookie to a file', () async {
      final dir = Directory.systemTemp.createTempSync('treble-fc-cookie');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Set-Cookie': 'session=SECRET', 'ETag': '"1"'}), body: [1]));
      final request = Request(uri: base, wire: mock).through(FcWire.decorator(cache: FcCache(path: dir.path)));
      await request.fetch();
      final file = dir.listSync().whereType<File>().single;
      expect(latin1.decode(file.readAsBytesSync()), isNot(contains('SECRET')));
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.headers.contains('set-cookie'), isFalse);
      expect(hit.headers.first('etag'), '"1"');
    });

    test('reads a cached body without blocking the event loop', () async {
      final wire = FakeWire(response: DefaultResponse(status: 200, bytes: List.filled(1024 * 1024, 7)));
      final request = Request(uri: base, wire: wire).through(FcWire.decorator(cache: cache));
      await request.fetch();
      var ticked = false;
      Timer.run(() => ticked = true);
      final hit = await request.fetch();
      expect(hit.valueOrNull?.bytes, hasLength(1024 * 1024));
      expect(ticked, isTrue);
    });

    test('concurrent writes of one label leave one file', () async {
      final written = await Future.wait([
        for (var i = 0; i < 10; i++) cache.write('a', [i]),
      ]);
      expect(written, everyElement(isTrue));
      expect(directory.listSync(), hasLength(1));
      expect(await cache.read('a'), hasLength(1));
    });

    test('FcWire keeps bodies apart for each host and each token', () async {
      final dir = await Directory.systemTemp.createTemp('treble-fc');
      final cache = FcCache(path: dir.path);
      Future<String?> get(String uri, MkWire wire, {String token = 'a'}) async => (await Request(
        uri: Uri.parse(uri),
        headers: Headers.of({'Authorization': 'Bearer $token'}),
        wire: wire,
      ).through(FcWire.decorator(cache: cache)).fetch()).valueOrNull?.text.valueOrNull;
      expect(await get('https://one.test/d', MkWire()..next(MkAnswer.text(200, 'one'))), 'one');
      expect(await get('https://two.test/d', MkWire()..next(MkAnswer.text(200, 'two'))), 'two');
      expect(
        await get('https://one.test/d', MkWire()..next(MkAnswer.text(200, 'other user')), token: 'b'),
        'other user',
      );
      expect(await get('https://one.test/d', MkWire()), 'one');
      final names = dir.listSync().map((f) => f.uri.pathSegments.last).toList();
      expect(names.every((name) => RegExp(r'^[0-9a-f]{32}$').hasMatch(name)), isTrue);
      expect(names.any((name) => name.contains('Bearer')), isFalse);
      await dir.delete(recursive: true);
    });
  });

  group('decorator', () {
    const origin = FakeWire();

    test('makes each wire with the options', () {
      bool never(Result<Response> result) => false;
      final random = Random(1);
      final retry =
          RetryWire.decorator(
                attempts: 7,
                delay: Duration.zero,
                jitter: const Duration(seconds: 1),
                retryWhen: never,
                random: random,
              )(origin)
              as RetryWire;
      expect(
        [retry.origin, retry.attempts, retry.delay, retry.jitter, retry.retryWhen, retry.random],
        [origin, 7, Duration.zero, const Duration(seconds: 1), never, random],
      );
      final backoff =
          BackoffWire.decorator(
                attempts: 4,
                delay: const Duration(seconds: 1),
                factor: 3,
                maxDelay: const Duration(seconds: 9),
                jitter: Duration.zero,
                retryWhen: never,
                random: random,
              )(origin)
              as BackoffWire;
      expect(
        [
          backoff.origin,
          backoff.attempts,
          backoff.delay,
          backoff.factor,
          backoff.maxDelay,
          backoff.jitter,
          backoff.retryWhen,
          backoff.random,
        ],
        [origin, 4, const Duration(seconds: 1), 3, const Duration(seconds: 9), Duration.zero, never, random],
      );
      final redirect = AutoRedirectingWire.decorator(maxRedirects: 2)(origin) as AutoRedirectingWire;
      expect(redirect.maxRedirects, 2);
      final limit = OneMinuteWire.decorator(limit: const Duration(seconds: 3))(origin) as OneMinuteWire;
      expect(limit.limit, const Duration(seconds: 3));
      final agent = UserAgentWire.decorator(agent: 'Test/1')(origin) as UserAgentWire;
      expect(agent.agent, 'Test/1');
      void log(Object? message) {}
      final verbose = VerboseWire.decorator(log: log)(origin) as VerboseWire;
      expect(verbose.log, log);
    });

    test('a caching decorator gives one store to each wire', () {
      final caching = CachingWire.decorator(flush: 'x');
      final first = caching(origin) as CachingWire;
      final second = caching(origin) as CachingWire;
      expect(first.store, same(second.store));
      expect(first.flush, 'x');
      final etag = ETagCachingWire.decorator();
      expect((etag(origin) as ETagCachingWire).store, same((etag(origin) as ETagCachingWire).store));
      final modified = LastModifiedCachingWire.decorator();
      expect(
        (modified(origin) as LastModifiedCachingWire).store,
        same((modified(origin) as LastModifiedCachingWire).store),
      );
      final fc = FcWire.decorator(cache: FcCache(path: Directory.systemTemp.path));
      expect((fc(origin) as FcWire).cache, same((fc(origin) as FcWire).cache));
    });

    test('requests through one caching decorator share the kept responses', () async {
      container.next(MkAnswer.text(200, 'kept'), count: 5);
      final request = Request(uri: await start(), wire: const HttpWire()).through(CachingWire.decorator());
      expect(await body(request), 'kept');
      expect(await body(request), 'kept');
      expect(container.queries, 1);
    });
  });

  group('HeaderBasedCachingWire', () {
    test('a 304 reply updates the kept headers', () async {
      var calls = 0;
      final api = Api(
        base: base,
        wire: FakeWire.handler((_) {
          calls++;
          return calls == 1
              ? Ok(
                  DefaultResponse.text(
                    status: 200,
                    body: 'v',
                    headers: Headers.of({'ETag': '"1"', 'Cache-Control': 'max-age=1', 'Content-Type': 'text/plain'}),
                  ),
                )
              : Ok(
                  DefaultResponse(
                    status: 304,
                    headers: Headers.of({'Cache-Control': 'max-age=99', 'Content-Length': '0', 'Content-Type': 'x/y'}),
                  ),
                );
        }),
      ).through(ETagCachingWire.decorator());
      await api.get('a');
      for (var i = 0; i < 2; i++) {
        final hit = (await api.get('a')).valueOrNull!;
        expect(hit.status, 200);
        expect(hit.text.valueOrNull, 'v');
        expect(hit.headers.values('cache-control'), ['max-age=99']);
        expect(hit.headers.first('etag'), '"1"');
        expect(hit.headers.first('content-type'), 'text/plain');
        expect(hit.headers.contains('content-length'), isFalse);
      }
    });
  });

  group('the flush pattern', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('treble-fc-pattern'));
    tearDown(() => dir.deleteSync(recursive: true));

    for (final (pattern, post, flushed) in <(Pattern, String, bool)>[
      (RegExp(r'^/v1/users$'), 'users', true),
      (RegExp(r'^/v1/users$'), 'users?notify=1', true),
      (RegExp(r'users$'), 'users', true),
      (RegExp(r'\?refresh=1$'), 'users?refresh=1', true),
      (RegExp(r'\?'), 'users', false),
      (RegExp(r'^/v1/users$'), 'users/7', false),
    ]) {
      for (final fc in [false, true]) {
        test(
          '$pattern ${flushed ? 'flushes' : 'does not flush'} for POST $post (${fc ? 'FcWire' : 'CachingWire'})',
          () async {
            var version = 0;
            final origin = FakeWire.handler(
              (request) async => Ok(DefaultResponse.text(status: 200, body: '${request.method.value} ${++version}')),
            );
            final decorator = fc
                ? FcWire.decorator(
                    flush: pattern,
                    cache: FcCache(path: dir.path),
                  )
                : CachingWire.decorator(flush: pattern);
            final api = Api(base: Uri.parse('https://api.test/v1'), wire: origin).through(decorator);
            // The kept response is of a path that the pattern does not match.
            expect((await api.get('items')).valueOrNull?.text.valueOrNull, 'GET 1');
            await api.post(post);
            final after = (await api.get('items')).valueOrNull?.text.valueOrNull;
            expect(after, flushed ? 'GET 3' : 'GET 1');
          },
        );
      }
    }
  });

  group('a request that started before a flush does not keep old data', () {
    Wire server(List<String> version) => FakeWire.handler((request) async {
      if (request.method == HttpMethod.get) {
        final seen = version.single;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return Ok(DefaultResponse.text(status: 200, body: seen));
      }
      version[0] = 'new';
      return Ok(DefaultResponse(status: 200));
    });

    Future<String?> run(Api api) async {
      final slow = api.get('item');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await api.post('save');
      expect((await slow).valueOrNull?.text.valueOrNull, 'old');
      return (await api.get('item')).valueOrNull?.text.valueOrNull;
    }

    test('CachingWire', () async {
      final api = Api(base: base, wire: server(['old'])).through(CachingWire.decorator(flush: RegExp('save')));
      expect(await run(api), 'new');
    });

    test('FcWire', () async {
      final dir = Directory.systemTemp.createTempSync('treble-fc-flush');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final api = Api(base: base, wire: server(['old'])).through(
        FcWire.decorator(
          flush: RegExp('save'),
          cache: FcCache(path: dir.path),
        ),
      );
      expect(await run(api), 'new');
    });
  });

  group('a request that starts during a change does not keep old data', () {
    // The server applies the change at the end of a slow POST. A GET that
    // starts after the first flush, but before the change, gets old data.
    Wire server(List<String> version) => FakeWire.handler((request) async {
      if (request.method == HttpMethod.post) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        version[0] = 'new';
        return Ok(DefaultResponse(status: 200));
      }
      return Ok(DefaultResponse.text(status: 200, body: version.single));
    });

    Future<String?> run(Api api) async {
      final save = api.post('save');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'old');
      await save;
      return (await api.get('item')).valueOrNull?.text.valueOrNull;
    }

    test('CachingWire', () async {
      final api = Api(base: base, wire: server(['old'])).through(CachingWire.decorator(flush: RegExp('save')));
      expect(await run(api), 'new');
    });

    test('FcWire', () async {
      final dir = Directory.systemTemp.createTempSync('treble-fc-change');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final api = Api(base: base, wire: server(['old'])).through(
        FcWire.decorator(
          flush: RegExp('save'),
          cache: FcCache(path: dir.path),
        ),
      );
      expect(await run(api), 'new');
    });

    test('CachingWire keeps the response of a GET that matches the flush pattern', () async {
      var calls = 0;
      final wire = FakeWire.handler((request) {
        calls++;
        return Ok(DefaultResponse.text(status: 200, body: 'v$calls'));
      });
      final store = MemoryResponseStore();
      final request = Request(
        uri: base.replace(path: '/flush'),
        wire: wire,
      ).through(CachingWire.decorator(flush: RegExp('flush'), store: store));
      expect(await body(request), 'v1');
      expect(store.length, 1);
    });
  });

  group('FcWire during and after a flush', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('treble-fc-during'));
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    var gets = 0;

    Api api(List<String> version) =>
        Api(
          base: base,
          wire: FakeWire.handler((request) {
            if (request.method == HttpMethod.post) version[0] = 'new';
            if (request.method == HttpMethod.get) gets++;
            return Ok(DefaultResponse.text(status: 200, body: version.single));
          }),
        ).through(
          FcWire.decorator(
            flush: RegExp('save'),
            cache: FcCache(path: dir.path),
          ),
        );

    Future<String?> text(Future<Result<Response>> result) async => (await result).valueOrNull?.text.valueOrNull;

    test('a request that starts during a flush asks the origin, and the flush removes the file', () async {
      gets = 0;
      final client = api(['old']);
      expect(await text(client.get('item')), 'old');
      final flush = client.post('save');
      final during = client.get('item');
      await flush;
      await during;
      expect(gets, 2, reason: 'the request during the flush must not use the file');
      expect(dir.listSync(), isEmpty);
      expect(await text(client.get('item')), 'new');
    });

    test(
      'after a flush that cannot remove a file, the wire does not read the cache until a flush succeeds',
      () async {
        final version = ['old'];
        final client = api(version);
        expect(await text(client.get('item')), 'old');
        // An open file cannot be deleted on Windows.
        final kept = dir.listSync().whereType<File>().single;
        final handle = kept.openSync();
        await client.post('save');
        expect(kept.existsSync(), isTrue);
        expect(await text(client.get('item')), 'new');
        version[0] = 'newer';
        expect(await text(client.get('item')), 'newer');
        handle.closeSync();
        // The next request removes the files. Then the cache works again.
        expect(await text(client.get('item')), 'newer');
        version[0] = 'newest';
        expect(await text(client.get('item')), 'newer');
      },
      skip: Platform.isWindows ? false : 'Only Windows refuses to delete an open file.',
    );
  });

  group('FcCache file modes', skip: Platform.isLinux || Platform.isMacOS ? false : 'POSIX modes only', () {
    late Directory root;

    setUp(() => root = Directory.systemTemp.createTempSync('treble-fc-mode'));
    tearDown(() => root.deleteSync(recursive: true));

    int mode(FileSystemEntity entity) => entity.statSync().mode & 0x1ff;
    Future<void> chmod(String mode, Directory dir) async =>
        expect((await Process.run('chmod', [mode, dir.path])).exitCode, 0);

    test('makes a new directory and its files private to the user', () async {
      final dir = Directory('${root.path}/a/b');
      final cache = FcCache(path: dir.path);
      expect(await cache.write('label', [1, 2, 3]), isTrue);
      expect(await cache.read('label'), [1, 2, 3]);
      expect(mode(dir), 0x1c0, reason: 'rwx------');
      final files = dir.listSync();
      expect(files, hasLength(1));
      expect(mode(files.single), 0x180, reason: 'rw-------');
    });

    test('keeps the mode of a directory that exists, and makes each file private', () async {
      final dir = Directory('${root.path}/given')..createSync();
      await chmod('755', dir);
      final cache = FcCache(path: dir.path);
      expect(await cache.write('label', [4]), isTrue);
      expect(await cache.read('label'), [4]);
      expect(mode(dir), 0x1ed, reason: 'rwxr-xr-x');
      expect(mode(dir.listSync().single), 0x180, reason: 'rw-------');
    });

    for (final shared in ['777', '1777', '775', '757']) {
      test('does not read or write a directory with mode $shared, which others can write', () async {
        final dir = Directory('${root.path}/shared');
        final cache = FcCache(path: dir.path);
        // A body that a different user puts in the directory.
        expect(await cache.write('label', [6]), isTrue);
        await chmod(shared, dir);
        expect(await cache.read('label'), isNull);
        expect(await cache.write('label', [7]), isFalse);
        final served = await Request(
          uri: base,
          wire: MkWire()..next(MkAnswer.text(200, 'server')),
        ).through(FcWire.decorator(cache: cache)).fetch();
        expect(served.valueOrNull?.text.valueOrNull, 'server');
      });
    }
  });

  group('FcCache default directory', () {
    String path({bool linux = true, Map<String, String> environment = const {}, String separator = '/'}) =>
        fcDefaultPath(linux: linux, environment: environment, temp: '/tmp', separator: separator);

    test('on Linux, is in the cache directory of the user, not in the shared /tmp', () {
      expect(
        path(environment: {'XDG_CACHE_HOME': '/home/ann/.c', 'HOME': '/home/ann'}),
        '/home/ann/.c/treble-fc-cache',
      );
      expect(path(environment: {'HOME': '/home/ann'}), '/home/ann/.cache/treble-fc-cache');
    });

    test('on Linux, ignores a variable that is not an absolute path', () {
      expect(path(environment: {'XDG_CACHE_HOME': 'cache', 'HOME': '/home/ann'}), '/home/ann/.cache/treble-fc-cache');
      expect(path(environment: {'XDG_CACHE_HOME': '', 'HOME': ''}), '/tmp/treble-fc-cache');
      expect(path(), '/tmp/treble-fc-cache');
    });

    test('on a different system, is in the temporary directory of the user', () {
      expect(path(linux: false, environment: {'HOME': '/Users/ann'}), '/tmp/treble-fc-cache');
      expect(
        fcDefaultPath(linux: false, environment: const {}, temp: r'C:\Temp', separator: r'\'),
        r'C:\Temp\treble-fc-cache',
      );
    });

    test('FcCache uses it', () {
      final expected = fcDefaultPath(
        linux: Platform.isLinux,
        environment: Platform.environment,
        temp: Directory.systemTemp.path,
        separator: Platform.pathSeparator,
      );
      expect(FcCache().directory.path, expected);
      expect(FcCache(path: 'own').directory.path, 'own');
    });
  });

  group('FcCache.invalidate', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('treble-fc-own'));
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('keeps the files and folders that the cache did not make', () async {
      final notes = File('${dir.path}/user-notes.txt')..writeAsStringSync('important');
      final hexLike = File('${dir.path}/${'a' * 31}')..writeAsStringSync('not a hash');
      final folder = Directory('${dir.path}/photos')..createSync();
      final cache = FcCache(path: dir.path);
      await cache.write('one', [1]);
      await cache.write('two', [2]);
      final temp = File('${dir.path}/${'0' * 32}.tmp-123-456')..writeAsBytesSync([9]);
      expect(await cache.invalidate(), isTrue);
      expect(await cache.read('one'), isNull);
      expect(await cache.read('two'), isNull);
      expect(temp.existsSync(), isFalse);
      expect(notes.readAsStringSync(), 'important');
      expect(hexLike.existsSync(), isTrue);
      expect(folder.existsSync(), isTrue);
    });

    test('an FcWire flush keeps the other files of the folder', () async {
      final notes = File('${dir.path}/user-notes.txt')..writeAsStringSync('important');
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'body'))
        ..next(MkAnswer());
      final api = Api(base: Uri.parse('https://api.test'), wire: mock).through(
        FcWire.decorator(
          flush: RegExp('save'),
          cache: FcCache(path: dir.path),
        ),
      );
      await api.get('item');
      await api.post('save');
      expect(notes.existsSync(), isTrue);
    });

    test('removes the temporary files of each version of the cache', () async {
      final names = ['${'0' * 32}.tmp-1-2', '${'1' * 32}.tmp-1-2-3', '${'2' * 32}.tmp-1-2-3-0a1b2c3d'];
      final temps = [
        for (final name in names) File('${dir.path}/$name')..writeAsBytesSync([9]),
      ];
      expect(await FcCache(path: dir.path).invalidate(), isTrue);
      for (final temp in temps) {
        expect(temp.existsSync(), isFalse, reason: temp.path);
      }
    });

    test('two isolates that write one label do not mix their bytes', () async {
      final path = dir.path;
      await Future.wait([Isolate.run(_fcWriter(path, 1)), Isolate.run(_fcWriter(path, 2))]);
      final cache = FcCache(path: path);
      for (var i = 0; i < 50; i++) {
        final bytes = (await cache.read('label-$i'))!;
        expect(bytes.toSet(), hasLength(1), reason: 'label-$i');
        expect(bytes, hasLength(100000 + bytes.first), reason: 'label-$i');
      }
    });

    test('is true for a folder that does not exist', () async {
      expect(await FcCache(path: '${dir.path}/missing').invalidate(), isTrue);
    });
  });

  group('MemoryResponseStore', () {
    test('MemoryResponseStore with a limit of 0 or less keeps nothing', () {
      for (final limit in [0, -1]) {
        final store = MemoryResponseStore(maxEntries: limit)..write('a', DefaultResponse(status: 200));
        expect(store.length, 0);
        expect(store.read('a'), isNull);
      }
    });

    test('MemoryResponseStore removes the least recently used response', () {
      final store = MemoryResponseStore(maxEntries: 2);
      final response = DefaultResponse(status: 200);
      store
        ..write('a', response)
        ..write('b', response);
      store.read('a');
      store.write('c', response);
      expect(store.length, 2);
      expect(store.read('b'), isNull);
      expect(store.read('a'), isNotNull);
      expect(store.read('c'), isNotNull);
      expect(MemoryResponseStore(maxEntries: null).maxEntries, isNull);
    });
  });

  group('FcCache', () {
    test('FcCache leaves no temporary file', () async {
      final dir = Directory.systemTemp.createTempSync('treble');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cache = FcCache(path: dir.path);
      expect(await cache.write('a', [1, 2]), isTrue);
      expect(await cache.write('a', [3]), isTrue);
      expect(await cache.read('a'), [3]);
      expect(dir.listSync(), hasLength(1));
    });
  });
}

/// Returns a task for an isolate that writes 50 labels to an [FcCache] in
/// [path]. Each body has only [byte], and a length of 100000 + [byte].
///
/// The task is made in a top-level function. Thus it captures only [path]
/// and [byte], which an isolate can receive.
Future<void> Function() _fcWriter(String path, int byte) => () async {
  final cache = FcCache(path: path);
  for (var i = 0; i < 50; i++) {
    await cache.write('label-$i', List.filled(100000 + byte, byte));
  }
};
