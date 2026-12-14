import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test/v1');

  group('MkWire', () {
    late MkWire mock;
    late Api api;

    setUp(() {
      mock = MkWire();
      api = Api(base: base, wire: mock);
    });

    test('gives the answer and records the query', () async {
      mock.next(MkAnswer.json(201, {'id': 7}).copyWith(reason: 'Created'));
      final result = await api.post('users', body: JsonBody({'name': 'Jeff'}), query: {'dry': 'no'});
      final response = result.valueOrNull!;
      expect(response.status, 201);
      expect(response.reason, 'Created');
      expect(response.headers.first('content-type'), 'application/json');
      expect(response.json.json().valueOrNull, {'id': 7});
      final query = mock.take().valueOrNull!;
      expect(
        query,
        allOf(
          hasRoute(HttpMethod.post, '/v1/users'),
          hasQuery('dry', ['no']),
          hasHeader('content-type', [startsWith('application/json')]),
          hasJson({'name': 'Jeff'}),
        ),
      );
      expect(mock.queries, 0);
      expect(mock.unused, 0);
    });

    test('selects the answer by its condition and count', () async {
      mock
        ..next(MkAnswer.text(200, 'user'), condition: hasRoute('GET', '/v1/users/7'), count: 2)
        ..next(MkAnswer.text(404, 'none'));
      expect((await api.get('items')).valueOrNull?.status, 404);
      expect((await api.get('users/7')).valueOrNull?.text.valueOrNull, 'user');
      expect(mock.unused, 1);
      expect((await api.get('users/7')).valueOrNull?.status, 200);
      expect(mock.unused, 0);
    });

    test('gives a status of 500 if no answer agrees', () async {
      final result = await api.get('users');
      expect(result.valueOrNull?.status, 500);
      expect(result.valueOrNull?.text.valueOrNull, 'No matching answers found.');
      expect(mock.queries, 0);
    });

    test('take and takeAll select queries by their answer', () async {
      mock
        ..next(MkAnswer.text(200, 'a'))
        ..next(MkAnswer.text(200, 'b'), count: 2);
      for (var i = 0; i < 3; i++) {
        await api.get('x');
      }
      expect(mock.takeAll(answer: answerHasBody('b')).valueOrNull, hasLength(2));
      expect(mock.take(answer: answerHasBody('b')).failureOrNull, isA<InvalidRequestFailure>());
      expect(mock.take().valueOrNull, isNotNull);
    });

    test('collects a stream body and keeps a request content type', () async {
      mock.next(MkAnswer());
      await api.put(
        'files/1',
        body: StreamBody(
          Stream.fromIterable([
            [1],
            [2, 3],
          ]),
        ),
        headers: Headers.of({'Content-Type': 'application/x-test'}),
      );
      final query = mock.take().valueOrNull!;
      expect(query, hasBodyBytes([1, 2, 3]));
      expect(query.headers.values('content-type'), ['application/x-test']);
    });

    test('sends the boundary of a multipart body, not the type of the request', () async {
      mock
        ..next(MkAnswer())
        ..next(MkAnswer());
      final json = Headers.of({'Content-Type': 'application/json'});
      await api.post('files', body: MultipartBody([const FieldPart('a', 'b')]), headers: json);
      final query = mock.take().valueOrNull!;
      final type = query.headers.values('content-type');
      expect(type, [startsWith('multipart/form-data; boundary=')]);
      expect(utf8.decode(query.body), contains('--${type.single.split('boundary=').last}\r\n'));
      await api.post('files', body: JsonBody({'a': 1}), headers: Headers.of({'Content-Type': 'application/x-json'}));
      expect(mock.take().valueOrNull!.headers.values('content-type'), ['application/x-json']);
    });

    test('sends the type of a form body, not a different type of the request', () async {
      mock
        ..next(MkAnswer())
        ..next(MkAnswer());
      final json = Headers.of({'Content-Type': 'application/json'});
      await api.post('files', body: FormBody().param('a', 'b'), headers: json);
      expect(mock.take().valueOrNull!.headers.values('content-type'), [
        'application/x-www-form-urlencoded; charset=utf-8',
      ]);
      final form = Headers.of({'Content-Type': 'Application/X-WWW-Form-Urlencoded'});
      await api.post('files', body: FormBody().param('a', 'b'), headers: form);
      expect(mock.take().valueOrNull!.headers.values('content-type'), ['Application/X-WWW-Form-Urlencoded']);
    });

    test('works with the wires of an Api', () async {
      mock
        ..next(MkAnswer(status: 503))
        ..next(MkAnswer.text(200, 'ok'));
      final retrying = api
          .through(RetryWire.decorator(delay: Duration.zero, jitter: Duration.zero))
          .through(UserAgentWire.decorator(agent: 'Test/1'));
      expect((await retrying.get('a')).valueOrNull?.text.valueOrNull, 'ok');
      expect(mock.takeAll(answer: anything).valueOrNull, everyElement(hasHeader('user-agent', ['Test/1'])));
    });

    test('gives a cancel and a body failure as failures', () async {
      mock.next(MkAnswer(), count: 2);
      final token = CancelToken()..cancel();
      expect((await api.get('a', cancelToken: token)).failureOrNull, isA<CancelledFailure>());
      final bad = await api.post('a', body: JsonBody(Object()));
      expect(bad.failureOrNull, isA<InvalidRequestFailure>());
      expect(mock.queries, 0);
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

    test('a negative count adds an answer that the mock never gives', () {
      final mock = MkWire()
        ..next(MkAnswer(), count: -3)
        ..next(MkAnswer());
      expect(mock.unused, 1);
    });
  });

  group('FakeWire.handler', () {
    test('returns the result of the handler for each request', () async {
      final api = Api(
        base: base,
        wire: FakeWire.handler(
          (request) => switch (request.uri.path) {
            '/v1/users/7' => Ok(DefaultResponse.text(status: 200, body: 'Jeff')),
            '/v1/slow' => const Err(TimeoutFailure('slow')),
            _ => Ok(DefaultResponse(status: 404)),
          },
        ),
      );
      expect((await api.get('users/7')).valueOrNull?.text.valueOrNull, 'Jeff');
      expect((await api.get('users/8')).valueOrNull?.status, 404);
      expect((await api.get('slow')).failureOrNull, isA<TimeoutFailure>());
    });

    test('an async handler and a cancel work', () async {
      final wire = FakeWire.handler((request) async => Ok(DefaultResponse(status: 204)));
      expect((await Request(uri: base, wire: wire).fetch()).valueOrNull?.status, 204);
      final token = CancelToken()..cancel();
      final cancelled = await Request(uri: base, wire: wire, cancelToken: token).fetch();
      expect(cancelled.failureOrNull, isA<CancelledFailure>());
    });

    test('FakeWire.copyWith with no response keeps the handler', () async {
      final wire = FakeWire.handler((_) => Ok(DefaultResponse(status: 418))).copyWith();
      expect((await Request(uri: base, wire: wire).fetch()).valueOrNull?.status, 418);
    });
  });

  group('matchers', () {
    MkQuery query(String body) => MkQuery(method: HttpMethod.post, uri: base, body: body.codeUnits);

    test('hasJson matches the decoded body and refuses text that is not JSON', () {
      expect(
        query('{"a": [1, 2]}'),
        hasJson({
          'a': [1, 2],
        }),
      );
      expect(query('{"a": 1}'), hasJson(containsPair('a', 1)));
      expect(query('not json'), isNot(hasJson(anything)));
    });

    test('hasRoute matches the method and the path', () {
      expect(query(''), hasRoute(HttpMethod.post, '/v1'));
      expect(query(''), isNot(hasRoute('GET', '/v1')));
      expect(query(''), hasRoute('POST', startsWith('/v')));
    });
  });

  group('MkServerContainer.unused', () {
    test('counts the answers that the server did not give', () async {
      final container = MkServerContainer()..next(MkAnswer.json(200, [1]), count: 2);
      final home = (await container.start()).valueOrNull!;
      expect(container.unused, 2);
      await Request(uri: home, wire: const HttpWire()).fetch();
      expect(container.unused, 1);
      await container.stop();
    });
  });

  group('scenario report', () {
    late MkWire mock;
    late Api api;

    setUp(() {
      mock = MkWire()
        ..next(MkAnswer.json(201, {'id': 7}), condition: hasRoute(HttpMethod.post, '/v1/users'))
        ..next(MkAnswer.text(200, 'list'), condition: hasMethod(HttpMethod.get), count: 2)
        ..next(MkAnswer(status: 404, reason: 'Not Found'), condition: hasPath('/v1/gone'))
        ..next(MkAnswer(status: 410), count: 0);
      api = Api(base: base, wire: mock);
    });

    test('describe shows the state of each answer and each query', () async {
      await api.post('users', body: JsonBody({'name': 'Jeff'}));
      await api.get('users');
      await api.delete('nothing');
      mock.take();
      final report = mock.describe();
      for (final line in [
        'MkWire scenario: 4 answers (2 not used), 3 queries (1 with no match)',
        '#1 [USED 1/1] MkAnswer(201 Created)',
        '#2 [PARTLY USED 1/2] MkAnswer(200 OK)',
        '#3 [NOT USED 0/1] MkAnswer(404 Not Found)',
        '#4 [NEVER 0/0] MkAnswer(410 Gone)',
        "when: `path`: '/v1/gone'",
        "when: (`method`: 'POST' and `path`: '/v1/users')",
        '1. POST https://api.test/v1/users -> #1 (201)',
        '2. GET https://api.test/v1/users -> #2 (200)',
        '3. DELETE https://api.test/v1/nothing -> NO MATCH (500)',
      ]) {
        expect(report, contains(line));
      }
    });

    test('describe shows an empty mock', () {
      expect(MkWire().describe(), allOf(contains('0 answers'), contains('0 queries'), contains('(none)')));
    });

    test('describe shows a condition that failed', () async {
      final failing = MkWire()..next(MkAnswer(), condition: predicate((_) => throw StateError('bad')));
      await Request(uri: base, wire: failing).fetch();
      expect(failing.describe(), contains('-> CONDITION FAILED: Bad state: bad (500)'));
    });

    test('debugPrint writes the report to the log', () async {
      final log = <String>[];
      mock.debugPrint(log: log.add);
      expect(log, [mock.describe()]);
    });

    test('verifyAllUsed gives a failure with the report until each answer is used', () async {
      final failure = mock.verifyAllUsed().failureOrNull! as UnusedAnswersFailure;
      expect(failure.unused, 4);
      expect(failure.report, contains('NOT USED'));
      expect(mock, isNot(allAnswersUsed));
      await api.post('users');
      await api.get('a');
      await api.get('b');
      await api.post('gone');
      expect(mock.verifyAllUsed().isOk, isTrue);
      expect(mock, allAnswersUsed);
    });

    test('allAnswersUsed shows the report in its message', () {
      final description = allAnswersUsed.describeMismatch(mock, StringDescription(), {}, false).toString();
      expect(description, allOf(contains('did not give 4 answers'), contains('#1 [NOT USED 0/1]')));
    });

    test('MkServerContainer gives the same report', () async {
      final container = MkServerContainer();
      addTearDown(container.stop);
      final home = (await container.start()).valueOrNull!;
      container
        ..next(MkAnswer.text(200, 'ok'))
        ..next(MkAnswer(status: 500));
      await Request(uri: home, wire: const HttpWire()).fetch();
      expect(
        container.describe(),
        allOf(startsWith('MkServerContainer scenario: 2 answers (1 not used)'), contains('#2 [NOT USED 0/1]')),
      );
      expect(container, isNot(allAnswersUsed));
    });
  });

  group('verbose log', () {
    test('is off by default', () async {
      final mock = MkWire()..next(MkAnswer());
      expect(mock.verboseLog, isNull);
      await Request(uri: base, wire: mock).fetch();
    });

    test('shows each answer, each query, and why a condition does not match', () async {
      final log = <String>[];
      final mock = MkWire(verboseLog: log.add)
        ..next(MkAnswer(status: 201), condition: hasMethod(HttpMethod.post))
        ..next(MkAnswer.text(200, 'list'), condition: hasPath('/v1/users'))
        ..next(MkAnswer(status: 410), count: 0);
      await Api(base: base, wire: mock).get('users', headers: Headers.of({'X-Trace': 't-1'}));
      await Api(base: base, wire: mock).put('users', body: const TextBody('hello'));
      final text = log.join('\n');
      for (final line in [
        '[MkWire] added answer #1: MkAnswer(201 Created), count 1',
        "[MkWire]   when: `method`: 'POST'",
        '[MkWire] query #1: GET https://api.test/v1/users',
        '[MkWire]   x-trace: t-1',
        "[MkWire]   answer #1 does not match: has `method` with value 'GET'",
        '[MkWire]   answer #2 matches: MkAnswer(200 OK), used 1/1',
        '[MkWire] query #2: PUT https://api.test/v1/users',
        '[MkWire]   body: hello',
        '[MkWire]   answer #2 skipped: used 1/1',
        '[MkWire]   answer #3 skipped: count is 0',
        '[MkWire]   no answer matches. reply: 500',
      ]) {
        expect(text, contains(line));
      }
      expect(log, everyElement(startsWith('[MkWire] ')));
    });

    test('shows a condition that fails, take, and takeAll', () async {
      final log = <String>[];
      final mock = MkWire()
        ..verboseLog = log.add
        ..next(MkAnswer(), condition: predicate((_) => throw StateError('bad')));
      await Request(uri: base, wire: mock).fetch();
      mock
        ..take()
        ..takeAll(answer: anything);
      final text = log.join('\n');
      expect(text, contains('answer #1 condition failed: Bad state: bad'));
      expect(text, contains('take: no query got an answer that is anything'));
      expect(text, contains('takeAll: no query got an answer'));
    });

    test('shows the start and the stop of MkServerContainer', () async {
      final log = <String>[];
      final container = MkServerContainer(verboseLog: log.add);
      final home = (await container.start()).valueOrNull!;
      container.next(MkAnswer());
      await Request(uri: home, wire: const HttpWire()).fetch();
      await container.stop();
      expect(log.first, '[MkServerContainer] started at $home');
      expect(log, contains('[MkServerContainer]   answer #1 matches: MkAnswer(200 OK), used 1/1'));
      expect(log.last, '[MkServerContainer] stopped');
    });
  });
}
