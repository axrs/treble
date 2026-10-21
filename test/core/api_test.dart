import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  group('Api.request', () {
    final api = Api(
      base: Uri.parse('https://example.com/v1'),
      wire: const FakeWire(),
      headers: Headers.of({'Accept': 'application/json', 'X-Team': 'a'}),
      timeouts: const Timeouts(request: Duration(seconds: 5)),
    );

    test('adds the path and the query to the base', () {
      final request = api.request(
        'users/7',
        query: {
          'expand': 'roles',
          'tag': ['a', 'b'],
        },
      );
      expect(request.uri.toString(), 'https://example.com/v1/users/7?expand=roles&tag=a&tag=b');
      expect(request.method, HttpMethod.get);
      expect(request.wire, same(api.wire));
    });

    test('adds no query mark for an empty query', () {
      expect(api.request('users').uri.toString(), 'https://example.com/v1/users');
    });

    test('a request header replaces the API header of the same name', () {
      final request = api.request('users', headers: Headers.of({'x-team': 'b', 'X-Trace': '1'}));
      expect(request.headers.values('x-team'), ['b']);
      expect(request.headers.first('accept'), 'application/json');
      expect(request.headers.first('x-trace'), '1');
    });

    test('uses the API timeouts unless the call gives other timeouts', () {
      expect(api.request('a').timeouts.request, const Duration(seconds: 5));
      final short = api.request('a', timeouts: const Timeouts(request: Duration(seconds: 1)));
      expect(short.timeouts.request, const Duration(seconds: 1));
    });

    test('a Request and an Api keep a copy of the decorators', () {
      final decorators = <WireDecorator>[UserAgentWire.new];
      final request = Request(uri: Uri.parse('https://api.test'), wire: const FakeWire(), decorators: decorators);
      final copy = Api(base: Uri.parse('https://api.test'), wire: const FakeWire(), decorators: decorators);
      decorators.add(BasicAuthWire.new);
      expect(request.decorators, hasLength(1));
      expect(copy.decorators, hasLength(1));
      expect(() => request.decorators.add(BasicAuthWire.new), throwsUnsupportedError);
      expect(() => copy.decorators.add(BasicAuthWire.new), throwsUnsupportedError);
      expect(() => request.through(BasicAuthWire.new).decorators.clear(), throwsUnsupportedError);
    });

    test('through and copyWith return new instances', () {
      final traced = api.through(UserAgentWire.decorator(agent: 'Test/1'));
      expect(api.decorators, isEmpty);
      expect(traced.decorators, hasLength(1));
      expect(traced.request('a').decorators, hasLength(1));
      final other = api.copyWith(base: Uri.parse('https://example.org'));
      expect(other.request('a').uri.host, 'example.org');
      expect(api.base.host, 'example.com');
    });

    test('Api.request removes a fragment of the base address', () {
      final api = Api(base: Uri.parse('https://x.test/v1#frag'), wire: MkWire());
      expect(api.request('users').uri.toString(), 'https://x.test/v1/users');
      expect(api.request('users', query: {'a': 1}).uri.toString(), 'https://x.test/v1/users?a=1');
    });

    test('Api keeps an encoded character of the base path', () {
      final api = Api(base: Uri.parse('https://x.test/b%2Bc'), wire: const FakeWire());
      expect(api.request('items?page=2').uri.toString(), 'https://x.test/b%2Bc/items?page=2');
    });
  });

  group('Api methods', () {
    late MkServerContainer container;
    late Api api;

    setUp(() async {
      container = MkServerContainer();
      final home = (await container.start()).valueOrNull!;
      api = Api(base: home.appendPath('v1'), wire: const HttpWire()).through(UserAgentWire.decorator(agent: 'Test/1'));
    });

    tearDown(() => container.stop());

    test('each method sends its HTTP method, path, and body', () async {
      container.next(MkAnswer.text(200, 'ok'), count: 5);
      const body = TextBody('data');
      final results = [
        await api.get('items', query: {'page': 2}),
        await api.post('items', body: body),
        await api.put('items/1', body: body),
        await api.patch('items/1', body: body),
        await api.delete('items/1'),
      ];
      expect(results.every((r) => r.valueOrNull?.status == 200), isTrue);
      final queries = [for (var i = 0; i < 5; i++) container.take().valueOrNull!];
      expect(
        [for (final q in queries) q.method],
        [
          HttpMethod.get,
          HttpMethod.post,
          HttpMethod.put,
          HttpMethod.patch,
          HttpMethod.delete,
        ],
      );
      expect(queries[0].uri.path, '/v1/items');
      expect(queries[0].uri.query, 'page=2');
      expect(queries[1].text.valueOrNull, 'data');
      expect(queries[2].uri.path, '/v1/items/1');
      expect(queries.every((q) => q.headers.first('user-agent') == 'Test/1'), isTrue);
    });

    test('a chain decodes the reply in one expression', () async {
      container.next(MkAnswer.text(201, '{"id": 7}'));
      final id = await api
          .post('users', body: JsonBody({'name': 'Jeff'}))
          .andThen((r) => r.rest.assertStatus(201))
          .andThen(
            (r) => r.json.decode(
              (json) => switch (json) {
                {'id': final int id} => Ok(id),
                _ => const Err<int>(DecodeFailure('no id')),
              },
            ),
          );
      expect(id.valueOrNull, 7);
    });

    test('a cancel token stops the call', () async {
      final token = CancelToken()..cancel();
      final result = await api.get('items', cancelToken: token);
      expect(result.failureOrNull, isA<CancelledFailure>());
    });
  });
}
