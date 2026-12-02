import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_http/io.dart' show pooledClient;
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  late MkServerContainer container;

  setUp(() => container = MkServerContainer());
  tearDown(() => container.stop());

  Future<Uri> start() async => (await container.start()).valueOrNull!;

  group('MkServerContainer', () {
    test('works as a server and records the query', () async {
      container.next(MkAnswer.text(200, 'works fine!'));
      final home = await start();
      final result = await Request(
        uri: home.appendPath('foo').queryParam('q', 'a b'),
        method: HttpMethod.post,
        headers: Headers.of({'User-Agent': 'Its me'}),
        body: const TextBody('some body'),
        wire: const HttpWire(),
      ).fetch();
      final response = result.valueOrNull!;
      expect(response.status, 200);
      expect(response.text.valueOrNull, startsWith('works'));
      expect(container.home, home);
      final query = container.take().valueOrNull!;
      expect(
        query,
        allOf(
          hasMethod(HttpMethod.post),
          hasPath('/foo'),
          hasQuery('q', ['a b']),
          hasHeader('user-agent', contains('Its me')),
          hasBody('some body'),
          hasBodyBytes(hasLength(9)),
        ),
      );
      expect(query.uri.toString(), startsWith(home.toString()));
      expect(container.queries, 0);
    });

    test(
      'gives answers in sequence with status, reason, and headers',
      () async {
        container
          ..next(
            MkAnswer.text(201, 'first').copyWith(
              reason: 'Made',
              headers: Headers.of({
                'X-Something': ['a', 'b'],
              }),
            ),
          )
          ..next(MkAnswer(status: 404, reason: 'Not Found'));
        final home = await start();
        final first = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
        final second = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
        expect(first.status, 201);
        expect(first.reason, 'Made');
        expect(first.headers.values('x-something').join(','), contains('a'));
        expect(first.text.valueOrNull, 'first');
        expect(second.status, 404);
        expect(second.bytes, isEmpty);
        expect(container.queries, 2);
      },
    );

    test('records duplicate headers', () async {
      container.next(MkAnswer());
      final home = await start();
      await Request(
        uri: home,
        headers: const Headers.empty().add('X-Dup', 'one').add('X-Dup', 'two'),
        wire: const HttpWire(),
      ).fetch();
      final query = container.take().valueOrNull!;
      expect(query.headers.values('x-dup').join(', '), 'one, two');
    });

    test('keeps a binary body', () async {
      const body = [0, 255, 254, 7];
      container.next(MkAnswer(body: body));
      final home = await start();
      final response = (await Request(
        uri: home,
        method: HttpMethod.put,
        body: BytesBody(body),
        wire: const HttpWire(),
      ).fetch()).valueOrNull!;
      expect(response.bytes, body);
      final query = container.take().valueOrNull!;
      expect(query.body, body);
      expect(query.text.failureOrNull, isA<DecodeFailure>());
    });

    test('gives an answer only if the condition matches', () async {
      container
        ..next(MkAnswer.text(200, 'for post'), condition: hasMethod('POST'))
        ..next(MkAnswer.text(200, 'for get'), condition: hasMethod('GET'));
      final home = await start();
      final get = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
      final post = (await Request(
        uri: home,
        method: HttpMethod.post,
        wire: const HttpWire(),
      ).fetch()).valueOrNull!;
      expect(get.text.valueOrNull, 'for get');
      expect(post.text.valueOrNull, 'for post');
    });

    test('gives an answer the specified number of times', () async {
      container.next(MkAnswer.text(200, 'again'), count: 2);
      final home = await start();
      final statuses = <int>[];
      for (var i = 0; i < 3; i++) {
        statuses.add((await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!.status);
      }
      expect(statuses, [200, 200, 500]);
      expect(container.queries, 2);
    });

    test('replies with 500 when no answer matches', () async {
      container.next(MkAnswer(), condition: hasPath('/other'));
      final home = await start();
      final response = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
      expect(response.status, 500);
      expect(response.text.valueOrNull, contains('No matching answers'));
      expect(container.queries, 0);
    });

    test('takes the query for a matching answer', () async {
      container
        ..next(MkAnswer.text(200, 'one'))
        ..next(
          MkAnswer.text(
            200,
            'two',
          ).copyWith(headers: Headers.of({'X-Mark': 'yes'})),
        )
        ..next(MkAnswer.text(200, 'two'));
      final home = await start();
      for (final path in ['a', 'b', 'c']) {
        await Request(uri: home.appendPath(path), wire: const HttpWire()).fetch();
      }
      final marked = container.take(answer: answerHasHeader('x-mark', ['yes']));
      expect(marked.valueOrNull, hasPath('/b'));
      final all = container.takeAll(answer: answerHasBody('two'));
      expect(all.valueOrNull, [hasPath('/c')]);
      expect(container.queries, 1);
      expect(container.take().valueOrNull, hasPath('/a'));
    });

    test('gives a failure when there is no query', () {
      expect(container.take().failureOrNull, isA<InvalidRequestFailure>());
      expect(
        container.take(answer: answerHasBody('x')).failureOrNull,
        isA<InvalidRequestFailure>(),
      );
      expect(
        container.takeAll(answer: answerHasBody('x')).failureOrNull,
        isA<InvalidRequestFailure>(),
      );
    });

    test('starts on a specified port and one time only', () async {
      final home = await start();
      final other = MkServerContainer();
      final busy = await other.start(port: home.port);
      expect(busy.failureOrNull, isA<ConnectionFailure>());
      final again = await container.start();
      expect(again.failureOrNull, isA<InvalidRequestFailure>());
      await container.stop();
      final refused = await Request(uri: home, wire: const HttpWire()).fetch();
      expect(refused.failureOrNull, isA<ConnectionFailure>());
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
  });

  group('MkWire and MkServerContainer agree', () {
    final base = Uri.parse('https://api.test');

    /// Returns the replies of [MkWire] and of [MkServerContainer] to a GET
    /// request, with [answer] as the only answer.
    Future<List<Response>> both(MkAnswer answer) async {
      final mock = MkWire()..next(answer);
      container.next(answer);
      final home = (await container.start()).valueOrNull!;
      final fromMock = (await Request(uri: base, wire: mock).fetch()).valueOrNull!;
      final fromServer = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
      return [fromMock, fromServer];
    }

    for (final MapEntry(key: name, value: answer) in {
      'a header value that is not ASCII': MkAnswer(headers: Headers.of({'X-A': 'café'})),
      'a header name that is not a token': MkAnswer(headers: Headers.of({'X A': 'v'})),
      'a status with four digits': MkAnswer(status: 1000),
      'a status with two digits': MkAnswer(status: 99),
    }.entries) {
      test('for $name, both give a clear 500', () async {
        for (final reply in await both(answer)) {
          expect(reply.status, 500);
          expect(reply.reason, 'Internal Server Error');
          expect(reply.text.valueOrNull, startsWith('The answer is not valid: '));
        }
      });
    }

    test('both give the empty reason of a status with no standard reason', () async {
      for (final reply in await both(MkAnswer(status: 299))) {
        expect(reply.status, 299);
        expect(reply.reason, '');
      }
    });

    test('both give the reason of a 500 for no answer', () async {
      final mock = MkWire();
      final home = (await container.start()).valueOrNull!;
      final fromMock = (await Request(uri: base, wire: mock).fetch()).valueOrNull!;
      final fromServer = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
      expect(fromMock.reason, fromServer.reason);
    });

    for (final status in [204, 304]) {
      test('for status $status with a body, both send no body and the connection stays usable', () async {
        final answer = MkAnswer(status: status, body: 'not sent'.codeUnits);
        final mock = MkWire()..next(answer);
        container
          ..next(answer)
          ..next(MkAnswer.text(200, 'next'));
        final home = (await container.start()).valueOrNull!;
        final client = pooledClient(maxConnectionsPerHost: 1);
        addTearDown(client.close);
        final fromMock = (await Request(uri: base, wire: mock).fetch()).valueOrNull!;
        final fromServer = (await Request(
          uri: home,
          wire: HttpWire(client: client),
        ).fetch()).valueOrNull!;
        for (final reply in [fromMock, fromServer]) {
          expect(reply.status, status);
          expect(reply.bytes, isEmpty);
        }
        final next = await Request(
          uri: home,
          wire: HttpWire(client: client),
        ).fetch();
        expect(next.valueOrNull?.text.valueOrNull, 'next');
      });
    }

    for (final status in [204, 304]) {
      test('for status $status with a Content-Length header, the server sends the reply', () async {
        final answer = MkAnswer(
          status: status,
          headers: Headers.of({'ETag': '"v1"', 'Content-Length': '1234', 'Transfer-Encoding': 'chunked'}),
        );
        container
          ..next(answer)
          ..next(MkAnswer.text(200, 'next'));
        final home = (await container.start()).valueOrNull!;
        final client = pooledClient(maxConnectionsPerHost: 1);
        addTearDown(client.close);
        final fromServer = await Request(
          uri: home,
          wire: HttpWire(client: client),
        ).fetch();
        expect(fromServer.valueOrNull?.status, status);
        expect(fromServer.valueOrNull?.headers.first('etag'), '"v1"');
        expect(fromServer.valueOrNull?.bytes, isEmpty);
        final next = await Request(
          uri: home,
          wire: HttpWire(client: client),
        ).fetch();
        expect(next.valueOrNull?.text.valueOrNull, 'next');
      });
    }

    test('a reply to HEAD has no body and gives the length of the body', () async {
      container
        ..next(MkAnswer.text(200, 'hello'))
        ..next(MkAnswer.text(200, 'next'));
      final home = (await container.start()).valueOrNull!;
      final client = pooledClient(maxConnectionsPerHost: 1);
      addTearDown(client.close);
      final head = (await Request(
        uri: home,
        method: HttpMethod.head,
        wire: HttpWire(client: client),
      ).fetch()).valueOrNull!;
      expect(head.bytes, isEmpty);
      expect(head.headers.first('content-length'), '5');
      final next = await Request(
        uri: home,
        wire: HttpWire(client: client),
      ).fetch();
      expect(next.valueOrNull?.text.valueOrNull, 'next');
    });

    test('both join repeated header values, except Set-Cookie', () async {
      final answer = MkAnswer(
        headers: Headers.of({
          'X-A': ['1', '2'],
          'Set-Cookie': ['a=1', 'b=2'],
        }),
      );
      for (final reply in await both(answer)) {
        expect(reply.headers.values('x-a'), ['1, 2']);
        expect(reply.headers.values('set-cookie'), ['a=1', 'b=2']);
      }
    });
  });
}
