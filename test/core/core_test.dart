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
