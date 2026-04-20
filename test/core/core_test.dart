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
}
