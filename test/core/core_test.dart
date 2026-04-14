import 'package:test/test.dart';
import 'package:treble/treble.dart';

void main() {
  group('HttpMethod', () {
    test('has the standard methods', () {
      expect(HttpMethod.get.value, 'GET');
      expect(HttpMethod.patch.value, 'PATCH');
      expect(const HttpMethod('PURGE').value, 'PURGE');
    });
  });
}
