import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test');

  group('Request.validate', () {
    Request request({Uri? uri, HttpMethod method = HttpMethod.get, Headers headers = const Headers.empty()}) =>
        Request(uri: uri ?? base, method: method, headers: headers, wire: const FakeWire());

    test('accepts a correct request', () {
      expect(request(headers: Headers.of({'X-Trace': 'a b'})).validate().isOk, isTrue);
    });

    test('refuses a URI that is not an absolute HTTP address', () {
      for (final uri in ['/relative', 'ftp://host/x', 'file:///tmp/x']) {
        expect(request(uri: Uri.parse(uri)).validate().failureOrNull, isA<InvalidRequestFailure>(), reason: uri);
      }
    });

    test('refuses a method, a header name, or a header value that is not valid', () {
      expect(request(method: const HttpMethod('GE T')).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'Bad Name': 'x'})).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'X-A': 'a\r\nInjected: yes'})).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'X-A': 'a\u0000'})).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'X-A': 'café'})).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'X-A': '€'})).validate().isErr, isTrue);
      expect(request(headers: Headers.of({'X-A': 'a\tb ~'})).validate().isOk, isTrue);
      expect(request(headers: Headers.of({'X-A': ''})).validate().isOk, isTrue);
    });

    test('refuses a port that is not from 1 to 65535', () {
      for (final uri in ['http://127.0.0.1:70000/x', 'http://127.0.0.1:0/x']) {
        expect(request(uri: Uri.parse(uri)).validate().failureOrNull, isA<InvalidRequestFailure>(), reason: uri);
      }
      expect(request(uri: Uri.parse('http://127.0.0.1:65535/x')).validate().isOk, isTrue);
    });

    test('refuses a time limit of zero or less, and accepts null and more than zero', () {
      Result<Request> check(Timeouts timeouts) => request().copyWith(timeouts: timeouts).validate();
      const zero = Duration.zero;
      const negative = Duration(seconds: -1);
      for (final (name, bad) in [
        ('connect zero', const Timeouts(connect: zero)),
        ('socket zero', const Timeouts(socket: zero)),
        ('request zero', const Timeouts(request: zero)),
        ('connect negative', const Timeouts(connect: negative)),
        ('socket negative', const Timeouts(socket: negative)),
        ('request negative', const Timeouts(request: negative)),
      ]) {
        final failure = check(bad).failureOrNull;
        expect(failure, isA<InvalidRequestFailure>(), reason: name);
        expect(failure?.retryable, isFalse, reason: name);
      }
      expect(check(const Timeouts(connect: zero)).failureOrNull?.message, contains('connect'));
      expect(check(const Timeouts()).isOk, isTrue);
      const micro = Duration(microseconds: 1);
      expect(check(const Timeouts(connect: micro, socket: micro, request: micro)).isOk, isTrue);
    });

    test('HttpWire refuses a port that is not valid, and RetryWire does not send again', () async {
      final result = await Request(
        uri: Uri.parse('http://127.0.0.1:70000/x'),
        wire: const HttpWire(),
      ).through(RetryWire.decorator(delay: Duration.zero)).fetch();
      expect(result.failureOrNull, isA<InvalidRequestFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
    });

    test('MkWire gives the failure, and RetryWire does not send again', () async {
      final mock = MkWire()..next(MkAnswer(), count: 3);
      final result = await Api(
        base: base,
        wire: mock,
      ).through(RetryWire.decorator(delay: Duration.zero)).get('a', headers: Headers.of({'Bad Name': 'x'}));
      expect(result.failureOrNull, isA<InvalidRequestFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
      expect(mock.queries, 0);
    });
  });

  group('Response.text', () {
    DefaultResponse response(List<int> bytes, [String? type]) => DefaultResponse(
      status: 200,
      headers: type == null ? const Headers.empty() : Headers.of({'Content-Type': type}),
      bytes: bytes,
    );

    test('uses the charset of the Content-Type header', () {
      expect(response(latin1.encode('café'), 'text/plain; charset=iso-8859-1').text.valueOrNull, 'café');
      expect(response(latin1.encode('café'), 'text/plain; charset="ISO-8859-1"').text.valueOrNull, 'café');
      expect(response(utf8.encode('café'), 'text/plain; charset=utf-8').text.valueOrNull, 'café');
      expect(response(utf8.encode('café')).text.valueOrNull, 'café');
    });

    test('removes a UTF-8 byte order mark', () {
      expect(response([0xEF, 0xBB, 0xBF, ...utf8.encode('hi')]).text.valueOrNull, 'hi');
    });

    test('tries UTF-8 for a charset that is not known, and knows usual names', () {
      expect(response(utf8.encode('café'), 'text/plain; charset=windows-1252').text.valueOrNull, 'café');
      expect(response(utf8.encode('café'), 'text/plain; charset=utf8').text.valueOrNull, 'café');
      expect(response(latin1.encode('café'), 'text/plain; charset=latin1').text.valueOrNull, 'café');
      expect(response([0xff], 'text/plain; charset=klingon').text.failureOrNull, isA<DecodeFailure>());
    });

    test('knows each style of the names of ISO-8859-1', () {
      for (final name in ['latin-1', 'Latin1', 'ISO8859-1', 'iso_8859-1', 'ISO_8859-1:1987', 'l1', 'cp819', 'IBM819']) {
        expect(response(latin1.encode('café'), 'text/plain; charset=$name').text.valueOrNull, 'café', reason: name);
      }
    });

    test('decodes ISO-8859-1 as Windows-1252, as a browser does', () {
      expect(response([0x93, 0x61, 0x94, 0x80], 'text/plain; charset=iso-8859-1').text.valueOrNull, '“a”€');
    });

    test('decodes ISO-8859-15', () {
      for (final name in ['iso-8859-15', 'ISO8859-15', 'latin-9', 'l9']) {
        expect(
          response([0x63, 0x61, 0x66, 0xe9, 0x20, 0xa4, 0xbd], 'text/plain; charset=$name').text.valueOrNull,
          'café €œ',
          reason: name,
        );
      }
    });
  });

  group('WebLinkingResponse', () {
    Map<String, WebLink> links(String header) =>
        DefaultResponse(status: 200, headers: Headers.of({'Link': header})).webLinking.links;

    test('a comma or a semicolon in a URI or a quoted value does not divide a link', () {
      final found = links('<https://x.test/?ids=1,2;3>; rel="next"; title="a, b; c", <https://x.test/last>; rel=last');
      expect(found['next']?.uri.toString(), 'https://x.test/?ids=1,2;3');
      expect(found['next']?.params['title'], 'a, b; c');
      expect(found['last']?.uri.toString(), 'https://x.test/last');
    });

    test('a link with more than one relation type is in the map for each type', () {
      final found = links('<https://x.test/p/9>; rel="last Prev"');
      expect(found.keys, unorderedEquals(['last', 'prev']));
    });

    test('ignores a part that is not a link', () {
      expect(links('nonsense, <https://x.test/a>; rel=a').keys, ['a']);
      expect(links(''), isEmpty);
    });
  });

  group('AutoRedirectingWire', () {
    late MkWire mock;
    late Api api;

    setUp(() {
      mock = MkWire();
      api = Api(
        base: base,
        wire: mock,
      ).through(AutoRedirectingWire.decorator()).through(TokenAuthWire.decorator(token: () => const Ok('secret')));
    });

    MkQuery last() => mock.takeAll(answer: anything).valueOrNull!.last;

    test('removes credentials for a redirect to a different origin', () async {
      mock
        ..next(
          MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
          condition: hasPath('/a'),
        )
        ..next(MkAnswer());
      await api.get('a', headers: Headers.of({'Cookie': 'id=1'}));
      final hop = last();
      expect(hop.uri.host, 'other.test');
      expect(hop, allOf(hasHeader('authorization', isEmpty), hasHeader('cookie', isEmpty)));
    });

    test('removes API key headers for a redirect to a different origin', () async {
      mock
        ..next(
          MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
          condition: hasPath('/a'),
        )
        ..next(MkAnswer());
      await api.get('a', headers: Headers.of({'X-Api-Key': 'key', 'x-goog-api-key': 'key', 'X-Trace': 't'}));
      final hop = last();
      expect(hop.uri.host, 'other.test');
      expect(
        hop,
        allOf(hasHeader('x-api-key', isEmpty), hasHeader('x-goog-api-key', isEmpty), hasHeader('x-trace', ['t'])),
      );
    });

    test('removes the extra credential headers for a redirect to a different origin', () async {
      final custom = Api(
        base: base,
        wire: mock,
        headers: Headers.of({'X-Tenant-Secret': 's'}),
      ).through(AutoRedirectingWire.decorator(extraCredentialHeaders: {'x-tenant-secret'}));
      mock
        ..next(
          MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
          condition: hasPath('/a'),
        )
        ..next(MkAnswer());
      await custom.get('a');
      expect(last(), hasHeader('x-tenant-secret', isEmpty));
    });

    test('keeps API key headers for a redirect to the same origin', () async {
      mock
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': '/b'})), condition: hasPath('/a'))
        ..next(MkAnswer());
      await api.get('a', headers: Headers.of({'X-Api-Key': 'key'}));
      expect(last(), hasHeader('x-api-key', ['key']));
    });

    test('keeps credentials for a redirect to the same origin', () async {
      mock
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': '/b'})), condition: hasPath('/a'))
        ..next(MkAnswer());
      await api.get('a');
      expect(last(), hasHeader('authorization', ['Bearer secret']));
    });

    test('a 303 reply changes a POST to a GET without a body', () async {
      mock
        ..next(MkAnswer(status: 303, headers: Headers.of({'Location': '/done'})), condition: hasPath('/post'))
        ..next(MkAnswer());
      await api.post('post', body: JsonBody({'a': 1}));
      final hop = last();
      expect(hop, allOf(hasMethod('GET'), hasPath('/done'), hasBodyBytes(isEmpty), hasHeader('content-type', isEmpty)));
    });

    test('a 307 reply keeps the method and the body', () async {
      mock
        ..next(MkAnswer(status: 307, headers: Headers.of({'Location': '/again'})), condition: hasPath('/post'))
        ..next(MkAnswer());
      await api.post('post', body: JsonBody({'a': 1}));
      expect(last(), allOf(hasMethod('POST'), hasJson({'a': 1})));
    });

    test('a 303 reply can follow with a body that is not repeatable', () async {
      mock
        ..next(MkAnswer(status: 303, headers: Headers.of({'Location': '/done'})), condition: hasPath('/upload'))
        ..next(MkAnswer.text(200, 'done'));
      final result = await api.post('upload', body: StreamBody(Stream.value([1])));
      expect(result.valueOrNull?.text.valueOrNull, 'done');
    });
  });

  group('caching wires', () {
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

  group('VerboseWire', () {
    test('hides secrets and cuts a long body', () async {
      final logs = <String>[];
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'x' * 50).copyWith(headers: Headers.of({'Set-Cookie': 'id=secret'})));
      await Request(
        uri: Uri.parse('https://user:pass@api.test/x'),
        headers: Headers.of({'Authorization': 'Bearer secret', 'Accept': 'text/plain'}),
        wire: mock,
      ).through(VerboseWire.decorator(log: (m) => logs.add('$m'), maxBody: 10)).fetch();
      final text = logs.join('\n');
      expect(text, isNot(contains('secret')));
      expect(text, isNot(contains('pass')));
      expect(text, contains('GET https://<hidden>@api.test/x'));
      expect(text, contains('Authorization: <hidden>'));
      expect(text, contains('Accept: text/plain'));
      expect(text, contains('xxxxxxxxxx... <40 more characters>'));
    });

    test('hides a user name with no password, because it is often a token', () async {
      final logs = <String>[];
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: Uri.parse('https://ghp_SECRET@api.test/x'),
        wire: mock,
      ).through(VerboseWire.decorator(log: (m) => logs.add('$m'))).fetch();
      expect(logs.first, startsWith('GET https://<hidden>@api.test/x'));
      expect(logs.join(), isNot(contains('SECRET')));
    });

    test('hides a token in the user name before a password', () async {
      final logs = <String>[];
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: Uri.parse('https://ghp_SECRET:x-oauth-basic@api.test/x'),
        wire: mock,
      ).through(VerboseWire.decorator(log: (m) => logs.add('$m'))).fetch();
      expect(logs.first, startsWith('GET https://<hidden>@api.test/x'));
      expect(logs.join(), isNot(contains('SECRET')));
    });
  });

  group('review fixes', () {
    test('a path with percent-encoding that is not UTF-8 does not throw', () async {
      final mock = MkWire()..next(MkAnswer(), count: 3);
      final api = Api(base: base, wire: mock);
      for (final path in ['users/%FF', 'users/%E2%82', 'users/%zz']) {
        expect((await api.get(path)).isOk, isTrue, reason: path);
      }
      // The encoded byte stays as it is. It is not encoded two times.
      expect(base.appendPath('%FF').toString(), 'https://api.test/%FF');
    });

    test('a query keeps its text', () {
      final api = Api(base: Uri.parse('https://api.test/v1?key=a%2Fb%20c'), wire: const FakeWire());
      expect(
        api.request('files?cred=AKIA%2F2024&x=%7E*', query: {'p': 'a b'}).uri.toString(),
        'https://api.test/v1/files?key=a%2Fb%20c&cred=AKIA%2F2024&x=~*&p=a+b',
      );
      expect(Uri.parse('https://x.test/?b=2&a=1').queryParam('b', 3).toString(), 'https://x.test/?b=2&a=1&b=3');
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

    test('GzipRequestWire removes a Content-Length header', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: base,
        method: HttpMethod.post,
        body: TextBody('a' * 5000),
        headers: Headers.of({'Content-Length': '5000'}),
        wire: mock,
      ).through(GzipRequestWire.decorator()).fetch();
      final query = mock.take().valueOrNull!;
      expect(query.headers.contains('content-length'), isFalse);
      expect(query.headers.first('content-encoding'), 'gzip');
    });

    test('pipe discards the body if the sink fails before it reads', () async {
      var cancelled = false;
      final body = StreamController<List<int>>(onCancel: () => cancelled = true);
      final reply = StreamedResponse(status: 200, body: body.stream);
      final result = await reply.pipe(_FailingSink());
      expect(result.failureOrNull, isA<SinkFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
      expect(cancelled, isTrue);
    });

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

    test('AutoRedirectingWire does not follow a 304', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 304, headers: Headers.of({'Location': '/other'})))
        ..next(MkAnswer.text(200, 'followed'));
      final result = await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 304);
      expect(mock.unused, 1);
    });

    test('MkAnswer uses the standard reason of its status', () {
      expect(MkAnswer.text(404, 'no').reason, 'Not Found');
      expect(MkAnswer(status: 201).reason, 'Created');
      expect(MkAnswer(status: 299).reason, '');
      expect(MkAnswer(status: 404, reason: 'Gone away').reason, 'Gone away');
      expect(MkAnswer().copyWith(status: 503).reason, 'Service Unavailable');
      expect(MkAnswer(reason: 'Fine').copyWith(body: [1]).reason, 'Fine');
    });

    test('MkWire gives no body for HEAD, 204, and 304', () async {
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'body'))
        ..next(MkAnswer.text(204, 'body'))
        ..next(MkAnswer.text(200, 'body'));
      final head = await Request(uri: base, method: HttpMethod.head, wire: mock).fetch();
      final empty = await Request(uri: base, wire: mock).fetch();
      final full = await Request(uri: base, wire: mock).fetch();
      expect([head, empty, full].map((r) => r.valueOrNull?.bytes.length), [0, 0, 4]);
    });
  });

  group('paths', () {
    test('appendPath keeps a trailing slash and does not encode two times', () {
      expect(base.appendPath('users/').toString(), 'https://api.test/users/');
      expect(base.appendPath('files/a%2Fb').toString(), 'https://api.test/files/a%2Fb');
      expect(base.appendPath('100%').toString(), 'https://api.test/100%25');
      expect(Uri.parse('https://api.test/v1/').appendPath('').toString(), 'https://api.test/v1/');
    });

    test('an Api path can have a query', () {
      final api = Api(base: base, wire: const FakeWire());
      final request = api.request('users?page=2&tag=a', query: {'tag': 'b'});
      expect(request.uri.path, '/users');
      expect(request.uri.queryParametersAll, {
        'page': ['2'],
        'tag': ['a', 'b'],
      });
    });
  });

  group('bug fixes', () {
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

    test('a redirected request knows the first URI', () {
      final first = Request(uri: base, wire: const FakeWire());
      expect(first.isCrossOriginRedirect, isFalse);
      final hop = first.copyWith(uri: Uri.parse('https://other.test'), redirectedFrom: () => base);
      expect(hop.isCrossOriginRedirect, isTrue);
      expect(hop.copyWith(uri: Uri.parse('https://API.test:443/x')).isCrossOriginRedirect, isFalse);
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

    test('a colon in a path is part of the path', () {
      final api = Api(base: Uri.parse('https://api.test/v1'), wire: const FakeWire());
      expect(api.request('files:search').uri.toString(), 'https://api.test/v1/files:search');
      expect(api.request('v2:batch/x?a=1&a=2#top').uri.toString(), 'https://api.test/v1/v2:batch/x?a=1&a=2');
      expect(api.request('x?q=a+b&bad=%zz&flag').uri.queryParametersAll, {
        'q': ['a b'],
        'bad': ['%zz'],
        'flag': [''],
      });
    });

    test('MkWire gives a failure for a body stream that fails', () async {
      final mock = MkWire()..next(MkAnswer());
      final result = await mock.send(
        Request(
          uri: base,
          method: HttpMethod.post,
          body: StreamBody(Stream.error(StateError('boom'))),
          wire: mock,
        ),
      );
      expect(result.failureOrNull, isA<ConnectionFailure>());
    });

    test('MkWire gives status 500 for a condition that throws', () async {
      final mock = MkWire()..next(MkAnswer(), condition: predicate((_) => throw StateError('bad')));
      final response = (await Request(uri: base, wire: mock).fetch()).valueOrNull!;
      expect(response.status, 500);
      expect(response.text.valueOrNull, contains('bad'));
    });

    test('MkWire joins the values of one header, as a transport does', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: base,
        wire: mock,
        headers: Headers.of({
          'X-List': ['a', 'b'],
          'Cookie': ['a=1', 'b=2'],
        }),
      ).fetch();
      final query = mock.take().valueOrNull!;
      expect(query, allOf(hasHeader('x-list', ['a, b']), hasHeader('cookie', ['a=1; b=2'])));
    });

    test('MkServerContainer replies 500 for a condition that throws, and does not hang', () async {
      final container = MkServerContainer();
      addTearDown(container.stop);
      final home = (await container.start()).valueOrNull!;
      container.next(MkAnswer(), condition: predicate((_) => throw StateError('bad')));
      final result = await Request(
        uri: home,
        wire: const HttpWire(),
        timeouts: const Timeouts(request: Duration(seconds: 5)),
      ).fetch();
      expect(result.valueOrNull?.status, 500);
    });

    test('MkServerContainer keeps a header value with a comma', () async {
      final container = MkServerContainer();
      addTearDown(container.stop);
      final home = (await container.start()).valueOrNull!;
      container.next(MkAnswer());
      await Request(
        uri: home,
        wire: const HttpWire(),
        headers: Headers.of({'Accept': 'text/html, application/json'}),
      ).fetch();
      expect(container.take().valueOrNull, hasHeader('accept', ['text/html, application/json']));
    });

    test('VerboseWire hides a header name in any letter case', () async {
      final log = <Object?>[];
      await Request(
        uri: base,
        wire: const FakeWire(),
        headers: Headers.of({'x-secret': 'tok'}),
      ).through((origin) => VerboseWire(origin, log: log.add, hidden: {'X-Secret'})).fetch();
      expect(log.first, allOf(contains('<hidden>'), isNot(contains('tok'))));
    });

    test('FakeWire.copyWith with no response keeps the handler', () async {
      final wire = FakeWire.handler((_) => Ok(DefaultResponse(status: 418))).copyWith();
      expect((await Request(uri: base, wire: wire).fetch()).valueOrNull?.status, 418);
    });
  });

  group('bug fixes 2', () {
    test('a path cannot move out of the base path', () {
      final api = Api(base: Uri.parse('https://api.test/v1/users'), wire: const FakeWire());
      expect(api.request('../admin').uri.path, '/v1/users/admin');
      expect(api.request('%2E%2E/%2e%2e/admin').uri.path, '/v1/users/admin');
      expect(api.request('a/b/../c/./d').uri.path, '/v1/users/a/c/d');
      expect(api.request('${Uri.encodeComponent('..')}/x').uri.path, '/v1/users/x');
    });

    test('saveTo keeps the old file if the transfer fails', () async {
      final dir = await Directory.systemTemp.createTemp('treble');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/report.pdf')..writeAsStringSync('old');
      final failed = StreamedResponse(status: 200, body: Stream<List<int>>.error(const ConnectionFailure('reset')));
      expect((await failed.saveTo(file)).isErr, isTrue);
      expect(file.readAsStringSync(), 'old');
      expect(dir.listSync(), hasLength(1));
      final good = StreamedResponse(status: 200, body: Stream.value(utf8.encode('new')));
      expect((await good.saveTo(file)).valueOrNull, 3);
      expect(file.readAsStringSync(), 'new');
      expect(dir.listSync(), hasLength(1));
    });

    test('FcCache leaves no temporary file', () async {
      final dir = Directory.systemTemp.createTempSync('treble');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cache = FcCache(path: dir.path);
      expect(await cache.write('a', [1, 2]), isTrue);
      expect(await cache.write('a', [3]), isTrue);
      expect(await cache.read('a'), [3]);
      expect(dir.listSync(), hasLength(1));
    });

    test('json.decode gives a DecodeFailure if the decoder throws', () {
      final response = DefaultResponse.text(status: 200, body: '{"id":"x"}');
      final result = response.json.decode((json) => Ok((json! as Map)['id'] as int));
      expect(result.failureOrNull, isA<DecodeFailure>());
    });

    test('a JsonBody that contains itself gives an InvalidRequestFailure', () {
      final map = <String, Object?>{};
      map['self'] = map;
      expect(JsonBody(map).encode().failureOrNull, isA<InvalidRequestFailure>());
      final shared = [1];
      expect(JsonBody({'a': shared, 'b': shared}).encode().isOk, isTrue);
    });

    test('VerboseWire hides secret fields', () async {
      final log = <Object?>[];
      final wire = FakeWire.handler(
        (_) => Ok(
          DefaultResponse.text(
            status: 200,
            body: '{"access_token":"tok-1","user":{"name":"a"}}',
            headers: Headers.of({'Content-Type': 'application/json'}),
          ),
        ),
      );
      await Request(
        uri: Uri.parse('https://api.test/token?api_key=k-1&page=2'),
        method: HttpMethod.post,
        wire: wire,
        body: FormBody({
          'grant_type': ['password'],
          'Password': ['hunter2'],
        }),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, allOf(contains('page=2'), contains('grant_type'), contains('"name":"a"')));
      for (final secret in ['k-1', 'hunter2', 'tok-1']) {
        expect(text, isNot(contains(secret)));
      }
      log.clear();
      await Request(
        uri: base,
        method: HttpMethod.post,
        wire: const FakeWire(),
        body: JsonBody({'token': 't-9'}),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      expect(log.first, isNot(contains('t-9')));
    });

    test('VerboseWire hides a secret field in each style of name', () async {
      final log = <Object?>[];
      final wire = FakeWire.handler(
        (_) => Ok(
          DefaultResponse.text(
            status: 200,
            body: '{"accessToken":"s-1","refreshToken":"s-2","idToken":"s-3","user":{"name":"a"}}',
            headers: Headers.of({'Content-Type': 'application/json'}),
          ),
        ),
      );
      await Request(
        uri: Uri.parse('https://api.test/login?Access-Token=s-4&page=2'),
        method: HttpMethod.post,
        wire: wire,
        body: JsonBody({'clientSecret': 's-5', 'PASSWORD': 's-6', 'sessionToken': 's-7', 'user': 'jeff'}),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, allOf(contains('page=2'), contains('jeff'), contains('"name":"a"')));
      for (final secret in ['s-1', 's-2', 's-3', 's-4', 's-5', 's-6', 's-7']) {
        expect(text, isNot(contains(secret)));
      }
    });

    test('VerboseWire hides the common API key headers', () async {
      final log = <Object?>[];
      await Request(
        uri: base,
        wire: const FakeWire(),
        headers: Headers.of({
          'X-Goog-Api-Key': 'h-1',
          'Api-Key': 'h-2',
          'X-Amz-Security-Token': 'h-3',
          'Private-Token': 'h-4',
          'X_API_KEY': 'h-5',
          'Accept': 'text/plain',
        }),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, contains('Accept: text/plain'));
      for (final secret in ['h-1', 'h-2', 'h-3', 'h-4', 'h-5']) {
        expect(text, isNot(contains(secret)));
      }
    });

    test('Response.text decodes Windows-1252', () {
      final response = DefaultResponse(
        status: 200,
        headers: Headers.of({'Content-Type': 'text/plain; charset=windows-1252'}),
        bytes: [0x93, 0x68, 0x69, 0x94, 0x80],
      );
      expect(response.text.valueOrNull, '“hi”€');
    });

    test('an onCancel callback runs in its own zone', () async {
      final errors = <Object>[];
      final token = CancelToken();
      runZonedGuarded(() => token.onCancel(() => throw StateError('cb')), (error, _) => errors.add(error));
      var other = false;
      token.onCancel(() => other = true);
      token.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(errors, [isA<StateError>()]);
      expect(other, isTrue);
    });

    test('BodyLimitWire refuses a large body', () async {
      final mock = MkWire()
        ..next(MkAnswer(body: List.filled(10, 1)), count: 3)
        ..next(MkAnswer(body: List.filled(3, 1)));
      Request request() => Request(uri: base, wire: mock).through(BodyLimitWire.decorator(maxBytes: 5));
      expect((await request().fetch()).failureOrNull, isA<BodyTooLargeFailure>());
      final chunks = Stream.fromIterable([
        [1, 2, 3],
        [4, 5, 6],
      ]);
      final reply = StreamedResponse(status: 200, body: chunks);
      expect((await reply.read(maxBytes: 5)).failureOrNull, isA<BodyTooLargeFailure>());
      const known = StreamedResponse(status: 200, body: Stream.empty(), length: 100);
      expect((await known.read(maxBytes: 5)).failureOrNull, isA<BodyTooLargeFailure>());
      expect((await request().stream()).failureOrNull, isA<BodyTooLargeFailure>());
    });

    test('BodyLimitWire stream gives an error event at the limit', () async {
      const origin = _ChunkWire([
        [1, 2, 3],
        [4, 5, 6],
      ]);
      final reply = (await const BodyLimitWire(
        origin,
        maxBytes: 5,
      ).stream(Request(uri: base, wire: origin))).valueOrNull!;
      expect((await reply.read()).failureOrNull, isA<BodyTooLargeFailure>());
      final small = (await const BodyLimitWire(
        origin,
        maxBytes: 6,
      ).stream(Request(uri: base, wire: origin))).valueOrNull!;
      expect((await small.read()).valueOrNull?.bytes, [1, 2, 3, 4, 5, 6]);
    });

    test('WebLink.resolve gives the full URI', () {
      final response = DefaultResponse(status: 200, headers: Headers.of({'Link': '</v1/users?page=2>; rel="next"'}));
      final next = response.webLinking.links['next']!.resolve(Uri.parse('https://api.test/v1/users'));
      expect(next.uri.toString(), 'https://api.test/v1/users?page=2');
      expect(next.rel, 'next');
    });

    test('a negative count adds an answer that the mock never gives', () {
      final mock = MkWire()
        ..next(MkAnswer(), count: -3)
        ..next(MkAnswer());
      expect(mock.unused, 1);
    });
  });
}

final class _ChunkWire implements StreamWire {
  const _ChunkWire(this.chunks);

  final List<List<int>> chunks;

  @override
  Future<Result<Response>> send(Request request) async => Ok(DefaultResponse(status: 200));

  @override
  Future<Result<StreamedResponse>> stream(Request request) async =>
      Ok(StreamedResponse(status: 200, body: Stream.fromIterable(chunks)));
}

final class _FailingSink implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) async => throw const FileSystemException('cannot open');

  @override
  Future<void> close() async {}
}
