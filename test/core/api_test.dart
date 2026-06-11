import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

void main() {
  group('Api.request', () {
    final api = Api(
      base: Uri.parse('https://example.com/v1'),
      wire: const FakeWire(),
      headers: Headers.of({'Accept': 'application/json', 'X-Team': 'a'}),
      timeouts: const Timeouts(read: Duration(seconds: 5)),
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
      expect(api.request('a').timeouts.read, const Duration(seconds: 5));
      final short = api.request('a', timeouts: const Timeouts(read: Duration(seconds: 1)));
      expect(short.timeouts.read, const Duration(seconds: 1));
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
}
