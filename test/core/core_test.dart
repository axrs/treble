import 'package:test/test.dart';
import 'package:treble/treble.dart';

void main() {
  group('Headers', () {
    test('ignores the letter case of names', () {
      final headers = Headers.of({'Content-Type': 'text/plain'});
      expect(headers.first('content-type'), 'text/plain');
      expect(headers.values('CONTENT-TYPE'), ['text/plain']);
      expect(headers.contains('x-other'), isFalse);
    });

    test('add returns a new instance and keeps the original', () {
      const empty = Headers.empty();
      final one = empty.add('Accept', 'a');
      final two = one.add('accept', 'b');
      expect(empty.isEmpty, isTrue);
      expect(one.values('Accept'), ['a']);
      expect(two.values('Accept'), ['a', 'b']);
    });

    test('set replaces and reset removes all values', () {
      final headers = Headers.of({
        'Accept': ['a', 'b'],
        'X-Id': 7,
      });
      expect(headers.set('ACCEPT', 'c').values('accept'), ['c']);
      final reset = headers.reset('accept');
      expect(reset.values('Accept'), isEmpty);
      expect(reset.first('x-id'), '7');
      expect(headers.values('Accept'), ['a', 'b']);
    });

    test('toMap groups values by lower-case name', () {
      final headers = const Headers.empty().add('A', '1').add('a', '2');
      expect(headers.toMap(), {
        'a': ['1', '2'],
      });
    });

    test('entries cannot be changed', () {
      final headers = Headers.of({'A': '1'});
      expect(
        () => headers.entries.add(const MapEntry('B', '2')),
        throwsUnsupportedError,
      );
    });

    test('compares by content', () {
      expect(Headers.of({'A': '1'}), Headers.of({'a': '1'}));
      expect(Headers.of({'A': '1'}), isNot(Headers.of({'A': '2'})));
    });
  });


  group('RequestUri', () {
    final home = Uri.parse('http://localhost:80/base/?a=1');

    test('adds query parameters and encodes them', () {
      final uri = home.queryParam('a', 2).queryParam('q', 'x y&z');
      expect(uri.queryParametersAll, {
        'a': ['1', '2'],
        'q': ['x y&z'],
      });
      expect(uri.toString(), contains('q=x+y%26z'));
      expect(home.queryParametersAll, {
        'a': ['1'],
      });
    });

    test('adds a map of query parameters', () {
      final uri = Uri.parse('http://localhost').queryParams({
        'a': ['1', '2'],
        'b': true,
      });
      expect(uri.queryParametersAll, {
        'a': ['1', '2'],
        'b': ['true'],
      });
    });

    test('appends path segments', () {
      expect(home.appendPath('/x/y').path, '/base/x/y');
      expect(Uri.parse('http://localhost').appendPath('a b').path, '/a%20b');
    });

    test('changes the port and the user information', () {
      expect(home.withPort(8080).port, 8080);
      expect(home.withUserInfo('jeff:secret').userInfo, 'jeff:secret');
      expect(home.port, 80);
    });

    final users = Uri.parse('https://x.test/v1/users');

    test('removes dot segments between encoded slashes', () {
      expect(users.appendPath('..%2F..%2Fadmin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..%5C..%5Cadmin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('a%2F.%2Fb').toString(), 'https://x.test/v1/users/a%2Fb');
      expect(users.appendPath('%2F..').toString(), 'https://x.test/v1/users');
    });

    test('a dot segment with a path parameter does not leave the base path', () {
      // Tomcat removes the text after `;` before it reads `..`.
      expect(users.appendPath('..;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..;x/..;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('%2e%2e;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..%3B/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('.;x/a').toString(), 'https://x.test/v1/users/a');
      expect(users.appendPath('a/..;/b').toString(), 'https://x.test/v1/users/b');
      expect(users.appendPath('a%2F..;%2Fadmin').toString(), 'https://x.test/v1/users/a%2Fadmin');
    });

    test('keeps a dot next to a percent escape', () {
      for (final name in ['a . b', '.été', 'résumé.', '"."', '. hidden', 'x .. y', '..é']) {
        final encoded = Uri.encodeComponent(name);
        final path = users.appendPath(encoded).path;
        expect(Uri.decodeComponent(path.split('/').last), name, reason: '$name became $path');
      }
    });

    test('keeps an encoded slash with no dot segment', () {
      expect(users.appendPath('a%2Fb').toString(), 'https://x.test/v1/users/a%2Fb');
      expect(users.appendPath('a..b%2Fc').toString(), 'https://x.test/v1/users/a..b%2Fc');
    });

    test('keeps each percent-encoded character of a segment', () {
      // A server reads `;`, `+`, and `=` in a path as different characters.
      for (final raw in ['a;b', 'a+b', 'a=b', 'a&b', 'a,b', 'a@b', 'a:b']) {
        final encoded = Uri.encodeComponent(raw);
        expect(users.appendPath(encoded).toString(), 'https://x.test/v1/users/$encoded', reason: raw);
      }
      // A byte that is not UTF-8 stays as it is.
      expect(users.appendPath('caf%E9').toString(), 'https://x.test/v1/users/caf%E9');
    });

    test('encodes each character that a segment cannot contain', () {
      expect(users.appendPath(r'a\b').toString(), r'https://x.test/v1/users/a%5Cb');
      expect(users.appendPath('100%').toString(), 'https://x.test/v1/users/100%25');
      expect(users.appendPath('é ?#').toString(), 'https://x.test/v1/users/%C3%A9%20%3F%23');
      expect(users.appendPath('a;b').toString(), 'https://x.test/v1/users/a;b');
    });

    test('keeps the text of the base path', () {
      expect(
        Uri.parse('https://x.test/a%3Bb/c%2Bd//g').appendPath('h').toString(),
        'https://x.test/a%3Bb/c%2Bd//g/h',
      );
    });

    test('keeps a trailing slash of the base for an empty segment', () {
      expect(Uri.parse('https://x.test/').appendPath('').toString(), 'https://x.test/');
      expect(Uri.parse('https://x.test/v1/').appendPath('..').toString(), 'https://x.test/v1/');
    });

    test('joins the base and the segments with one slash', () {
      expect(Uri.parse('https://x.test/v1/').appendPath('users').toString(), 'https://x.test/v1/users');
      expect(Uri.parse('https://x.test').appendPath('users/').toString(), 'https://x.test/users/');
      expect(Uri.parse('https://x.test/v1').appendPath('/').toString(), 'https://x.test/v1/');
    });
  });

  group('HttpMethod', () {
    test('has the standard methods', () {
      expect(HttpMethod.get.value, 'GET');
      expect(HttpMethod.patch.value, 'PATCH');
      expect(const HttpMethod('PURGE').value, 'PURGE');
    });
  });

  group('CancelToken.onCancel', () {
    test('calls each callback one time after cancel', () async {
      final token = CancelToken();
      var calls = 0;
      void count() => calls++;
      token
        ..onCancel(count)
        ..onCancel(count);
      token
        ..cancel()
        ..cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
    });

    test('a removed callback is not called, and the other stays', () async {
      final token = CancelToken();
      var calls = 0;
      void count() => calls++;
      final remove = token.onCancel(count);
      token.onCancel(count);
      remove();
      remove();
      token.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
    });

    test('calls the callback soon for a token that is cancelled already', () async {
      final token = CancelToken()..cancel();
      var called = false;
      final remove = token.onCancel(() => called = true);
      expect(called, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(called, isTrue);
      remove();
    });

    test('a callback removed after cancel, before it runs, does not run', () async {
      final token = CancelToken();
      var calls = 0;
      final remove = token.onCancel(() => calls++);
      token.cancel();
      remove();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 0);
    });

    test('a callback that is not removed still runs one time', () async {
      final token = CancelToken();
      var calls = 0;
      token
        ..onCancel(() => calls++)
        ..cancel()
        ..cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
    });

    test('the remove function of onCancel works on a cancelled token', () async {
      final token = CancelToken()..cancel();
      var called = false;
      token.onCancel(() => called = true)();
      await Future<void>.delayed(Duration.zero);
      expect(called, isFalse);
    });
  });

  group('CancelToken', () {
    test('cancels one time', () async {
      final token = CancelToken();
      expect(token.isCancelled, isFalse);
      token.cancel();
      token.cancel();
      expect(token.isCancelled, isTrue);
      await token.whenCancelled;
    });
  });
}
