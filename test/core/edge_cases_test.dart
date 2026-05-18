import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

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
  });
}
