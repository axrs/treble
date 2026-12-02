import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

void main() {
  Response tagged(String body) => DefaultResponse.text(status: 200, body: body, headers: Headers.of({'ETag': '"1"'}));

  final base = Uri.parse('https://api.test/v1');
  late MkWire mock;
  late MemoryResponseStore store;
  late Api api;

  MkAnswer body(String text, {String? etag}) =>
      MkAnswer.text(200, text).copyWith(headers: etag == null ? const Headers.empty() : Headers.of({'ETag': etag}));
  MkAnswer head({String? etag, int status = 200}) =>
      MkAnswer(status: status, headers: etag == null ? const Headers.empty() : Headers.of({'ETag': etag}));

  List<String> methods() => [for (final query in mock.takeAll(answer: anything).valueOr(const [])) query.method.value];

  setUp(() {
    mock = MkWire();
    store = MemoryResponseStore();
    api = Api(base: base, wire: mock).through(ETagCheckingWire.cached(store: store));
  });

  test('the first request fetches and caches the response, with no check', () async {
    mock.next(body('one', etag: '"1"'), condition: hasMethod('GET'));
    expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'one');
    expect(methods(), ['GET']);
    expect(store.length, 1);
  });

  test('a HEAD reply with the same ETag gives the cached response', () async {
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(etag: 'W/"1"'), condition: hasMethod('HEAD'), count: 2);
    await api.get('item');
    expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'one');
    expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'one');
    expect(methods(), ['GET', 'HEAD', 'HEAD']);
    expect(mock, allAnswersUsed);
  });

  test('a HEAD reply with a different ETag fetches and caches the new response', () async {
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(etag: '"2"'), condition: hasMethod('HEAD'))
      ..next(body('two', etag: '"2"'), condition: hasMethod('GET'))
      ..next(head(etag: '"2"'), condition: hasMethod('HEAD'));
    await api.get('item');
    expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'two');
    expect((await api.get('item')).valueOrNull?.text.valueOrNull, 'two');
    expect(methods(), ['GET', 'HEAD', 'GET', 'HEAD']);
  });

  test('a failed check status fetches the resource again', () async {
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(status: 405), condition: hasMethod('HEAD'))
      ..next(MkAnswer(status: 404, reason: 'Not Found'), condition: hasMethod('GET'));
    await api.get('item');
    expect((await api.get('item')).valueOrNull?.status, 404);
    expect(store.length, 0);
  });

  test('a cached response with no ETag is fetched again', () async {
    mock.next(body('plain'), condition: hasMethod('GET'), count: 2);
    await api.get('item');
    await api.get('item');
    expect(methods(), ['GET', 'GET']);
  });

  test('a check that fails gives the failure', () async {
    var calls = 0;
    final wire = FakeWire.handler((request) {
      calls++;
      return request.method == HttpMethod.head
          ? const Err(ConnectionFailure('down'))
          : Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"1"'})));
    });
    final offline = Api(base: base, wire: wire).through(ETagCheckingWire.cached());
    await offline.get('item');
    expect((await offline.get('item')).failureOrNull, isA<ConnectionFailure>());
    expect(calls, 2);
  });

  test('the check request has the headers of the request and no body', () async {
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(etag: '"1"'), condition: hasMethod('HEAD'));
    final headers = Headers.of({'Accept': 'text/plain'});
    await api.get('item', headers: headers);
    await api.get('item', headers: headers);
    final check = mock.takeAll(answer: anything).valueOrNull!.last;
    expect(check, allOf(hasMethod('HEAD'), hasHeader('accept', ['text/plain']), hasBodyBytes(isEmpty)));
  });

  test('a different check method can replace HEAD', () async {
    final options = Api(
      base: base,
      wire: mock,
    ).through(ETagCheckingWire.cached(checkMethod: HttpMethod.options));
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(etag: '"1"'), condition: hasMethod('OPTIONS'));
    await options.get('item');
    expect((await options.get('item')).valueOrNull?.text.valueOrNull, 'one');
    expect(methods(), ['GET', 'OPTIONS']);
  });

  test('requests that are not GET pass through with no check', () async {
    mock.next(MkAnswer(status: 201), condition: hasMethod('POST'), count: 2);
    await api.post('item');
    await api.post('item');
    expect(methods(), ['POST', 'POST']);
  });

  test('a cancelled request gives a CancelledFailure', () async {
    final token = CancelToken()..cancel();
    expect((await api.get('item', cancelToken: token)).failureOrNull, isA<CancelledFailure>());
  });

  test('the decorator works with a CachingWire that shares the store', () async {
    final manual = Api(
      base: base,
      wire: mock,
    ).through(CachingWire.decorator(store: store)).through(ETagCheckingWire.decorator(store: store));
    mock
      ..next(body('one', etag: '"1"'), condition: hasMethod('GET'))
      ..next(head(etag: '"1"'), condition: hasMethod('HEAD'));
    await manual.get('item');
    expect((await manual.get('item')).valueOrNull?.text.valueOrNull, 'one');
    expect(methods(), ['GET', 'HEAD']);
  });

  group('a server that refuses the check method', () {
    test('does not send the check again to a server that refuses HEAD', () async {
      var heads = 0;
      var gets = 0;
      final wire = FakeWire.handler((request) {
        if (request.method == HttpMethod.head) {
          heads++;
          return Ok(DefaultResponse(status: 405));
        }
        gets++;
        return Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"1"'})));
      });
      final api = Api(base: base, wire: wire).through(ETagCheckingWire.cached());
      for (var i = 0; i < 4; i++) {
        expect((await api.get('a')).valueOrNull?.status, 200);
      }
      expect(heads, 1);
      expect(gets, 4);
    });
  });

  group('recheckAfter', () {
    /// Sends three GET requests. The server refuses HEAD until the third.
    /// Returns the number of HEAD requests.
    Future<int> heads(Duration recheckAfter) async {
      var heads = 0;
      var headStatus = 405;
      final wire = FakeWire.handler((request) {
        if (request.method == HttpMethod.head) {
          heads++;
          return Ok(DefaultResponse(status: headStatus, headers: Headers.of({'ETag': '"1"'})));
        }
        return Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"1"'})));
      });
      final api = Api(base: base, wire: wire).through(ETagCheckingWire.cached(recheckAfter: recheckAfter));
      await api.get('a');
      await api.get('a');
      expect(heads, 1);
      headStatus = 200;
      await api.get('a');
      return heads;
    }

    test('tries the check again when the time is over', () async {
      expect(await heads(Duration.zero), 2);
    });

    test('does not try the check again before the time is over', () async {
      expect(await heads(const Duration(hours: 1)), 1);
    });
  });

  group('a flush during a check', () {
    /// Caches `old`, starts a second GET whose check waits for a gate,
    /// flushes, then lets the check give the result of [check]. Returns
    /// the store.
    Future<MemoryResponseStore> run(Result<Response> Function() check, {Result<Response>? afterCheck}) async {
      var version = 'old';
      final gate = Completer<void>();
      final wire = FakeWire.handler((request) async {
        if (request.method == HttpMethod.post) {
          version = 'new';
          return Ok(DefaultResponse(status: 200));
        }
        if (request.method == HttpMethod.head) {
          await gate.future;
          return check();
        }
        if (afterCheck != null && version == 'new') return afterCheck;
        return Ok(DefaultResponse.text(status: 200, body: version, headers: Headers.of({'ETag': '"$version"'})));
      });
      final store = MemoryResponseStore();
      final api = Api(
        base: Uri.parse('https://x.test'),
        wire: wire,
      ).through(ETagCheckingWire.cached(store: store, flush: RegExp('save')));
      await api.get('item');
      expect(store.length, 1);
      final checking = api.get('item');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await api.post('save');
      expect(store.length, 0);
      gate.complete();
      await checking;
      return store;
    }

    test('when the check fails', () async {
      final store = await run(() => const Err(ConnectionFailure('down')));
      expect(store.length, 0);
    });

    test('when the request after the check fails', () async {
      final store = await run(
        () => Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"changed"'}))),
        afterCheck: const Err(ConnectionFailure('down')),
      );
      expect(store.length, 0);
    });

    test('a flush during a check with the same ETag removes the response', () async {
      final store = MemoryResponseStore();
      final wire = FakeWire.handler((request) async {
        if (request.method == HttpMethod.get) return Ok(tagged('v1'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"1"'})));
      });
      final checked = ETagCheckingWire.cached(store: store, flush: RegExp('^/flush'));
      Request request(String path, [HttpMethod method = HttpMethod.get]) => Request(
        uri: base.replace(path: path),
        method: method,
        wire: wire,
      ).through(checked);
      await request('/x').fetch();
      final check = request('/x').fetch();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await request('/flush', HttpMethod.post).fetch();
      expect((await check).valueOrNull?.text.valueOrNull, 'v1');
      expect(store.length, 0);
    });
  });

  group('a failure keeps the cached response', () {
    test('keeps the cached response if the request after a check fails', () async {
      var calls = 0;
      final wire = FakeWire.handler((request) {
        calls++;
        return switch (calls) {
          1 => Ok(DefaultResponse.text(status: 200, body: 'v1', headers: Headers.of({'ETag': '"1"'}))),
          2 => Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"2"'}))),
          3 => const Err(ConnectionFailure('down')),
          4 => Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"1"'}))),
          _ => fail('no more requests'),
        };
      });
      final store = MemoryResponseStore();
      final api = Api(base: base, wire: wire).through(ETagCheckingWire.cached(store: store));
      expect((await api.get('a')).valueOrNull?.text.valueOrNull, 'v1');
      expect((await api.get('a')).failureOrNull, isA<ConnectionFailure>());
      expect((await api.get('a')).valueOrNull?.text.valueOrNull, 'v1');
    });

    test('but it keeps the cached response if the check fails with no flush', () async {
      var calls = 0;
      final wire = FakeWire.handler((request) {
        calls++;
        return calls == 1
            ? Ok(DefaultResponse.text(status: 200, body: 'v1', headers: Headers.of({'ETag': '"1"'})))
            : const Err(ConnectionFailure('down'));
      });
      final store = MemoryResponseStore();
      final api = Api(base: Uri.parse('https://x.test'), wire: wire).through(ETagCheckingWire.cached(store: store));
      await api.get('item');
      expect((await api.get('item')).failureOrNull, isA<ConnectionFailure>());
      expect(store.length, 1);
    });

    for (final method in [HttpMethod.get, HttpMethod.head]) {
      test('a ${method.value} check with a 5xx reply keeps the cached response', () async {
        final store = MemoryResponseStore();
        var calls = 0;
        final wire = FakeWire.handler((request) {
          calls++;
          return Ok(calls == 2 ? DefaultResponse(status: 503) : tagged('v$calls'));
        });
        final checked = ETagCheckingWire.cached(store: store, checkMethod: method);
        Future<Result<Response>> get() => Request(uri: base, wire: wire).through(checked).fetch();
        await get();
        expect((await get()).valueOrNull?.status, 503);
        expect(store.length, 1);
        // The server is back with the same ETag. The cached response is used.
        expect((await get()).valueOrNull?.text.valueOrNull, 'v1');
      });
    }

    test('a 5xx reply to the request after a check keeps the cached response', () async {
      final store = MemoryResponseStore();
      var calls = 0;
      final wire = FakeWire.handler((request) {
        calls++;
        return switch (calls) {
          1 => Ok(tagged('v1')),
          2 => Ok(DefaultResponse(status: 200, headers: Headers.of({'ETag': '"2"'}))),
          _ => Ok(DefaultResponse(status: 500)),
        };
      });
      final checked = ETagCheckingWire.cached(store: store);
      Future<Result<Response>> get() => Request(uri: base, wire: wire).through(checked).fetch();
      await get();
      expect((await get()).valueOrNull?.status, 500);
      expect(store.length, 1);
    });

    test('a network failure of a GET check keeps the cached response', () async {
      final store = MemoryResponseStore();
      var calls = 0;
      final wire = FakeWire.handler((request) {
        calls++;
        return calls == 2 ? const Err(ConnectionFailure('down')) : Ok(tagged('v$calls'));
      });
      final checked = ETagCheckingWire.cached(store: store, checkMethod: HttpMethod.get);
      Future<Result<Response>> get() => Request(uri: base, wire: wire).through(checked).fetch();
      await get();
      expect((await get()).failureOrNull, isA<ConnectionFailure>());
      expect(store.length, 1);
    });
  });

  group('ETagCheckingWire', () {
    test('ETagCheckingWire with a GET check does not use the cache for the check', () async {
      var tag = '"1"';
      var calls = 0;
      final wire = FakeWire.handler((_) {
        calls++;
        return Ok(DefaultResponse.text(status: 200, body: 'v$tag', headers: Headers.of({'ETag': tag})));
      });
      final request = Request(uri: base, wire: wire).through(ETagCheckingWire.cached(checkMethod: HttpMethod.get));
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'v"1"');
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'v"1"');
      tag = '"2"';
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'v"2"');
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'v"2"');
      expect(calls, 4);
    });

    test('ETagCheckingWire keeps the cached response if the check fails', () async {
      var down = false;
      final wire = FakeWire.handler(
        (_) => down
            ? const Err(ConnectionFailure('down'))
            : Ok(DefaultResponse.text(status: 200, body: 'v', headers: Headers.of({'ETag': '"1"'}))),
      );
      final store = MemoryResponseStore();
      final request = Request(uri: base, wire: wire).through(ETagCheckingWire.cached(store: store));
      await request.fetch();
      down = true;
      expect((await request.fetch()).failureOrNull, isA<ConnectionFailure>());
      expect(store.length, 1);
    });
  });
}
