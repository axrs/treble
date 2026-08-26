import 'package:test/test.dart';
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
}
