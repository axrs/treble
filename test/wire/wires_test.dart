import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test');

  late MkServerContainer container;

  setUp(() => container = MkServerContainer());
  tearDown(() => container.stop());

  Future<Uri> start() async => (await container.start()).valueOrNull!;

  group('UserAgentWire', () {
    test('adds the header', () async {
      container.next(MkAnswer());
      await Request(uri: await start(), wire: const HttpWire()).through(UserAgentWire.new).fetch();
      expect(container.take().valueOrNull, hasHeader('User-Agent', ['Treble']));
    });

    test('keeps a header that the request has', () async {
      container.next(MkAnswer());
      await Request(
        uri: await start(),
        headers: Headers.of({'user-agent': 'mine'}),
        wire: const HttpWire(),
      ).through((origin) => UserAgentWire(origin, agent: 'other')).fetch();
      expect(container.take().valueOrNull, hasHeader('User-Agent', ['mine']));
    });
  });

  group('BasicAuthWire', () {
    test('sends the credentials of the URI', () async {
      container.next(MkAnswer());
      final home = await start();
      await Request(
        uri: home.withUserInfo('jeff:se%20cret'),
        wire: const HttpWire(),
      ).through(BasicAuthWire.new).fetch();
      final expected = 'Basic ${base64.encode(utf8.encode('jeff:se cret'))}';
      expect(
        container.take().valueOrNull,
        hasHeader('Authorization', [expected]),
      );
    });

    test('sends an empty password after a colon for a user with no password', () async {
      for (final (info, expected) in [('token', 'token:'), ('jeff:', 'jeff:'), ('a:b:c%3Ad', 'a:b:c:d')]) {
        late Request seen;
        await Request(
          uri: Uri.parse('https://$info@x.test/'),
          wire: FakeWire.handler((request) {
            seen = request;
            return Ok(DefaultResponse(status: 200));
          }),
        ).through(BasicAuthWire.new).fetch();
        expect(seen.headers.first('Authorization'), 'Basic ${base64.encode(utf8.encode(expected))}', reason: info);
      }
    });

    test('does not change a request without user information', () async {
      const wire = BasicAuthWire(FakeWire());
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: wire,
      ).fetch();
      expect(result.valueOrNull?.status, 200);
      container.next(MkAnswer());
      await Request(uri: await start(), wire: const HttpWire()).through(BasicAuthWire.new).fetch();
      expect(container.take().valueOrNull, hasHeader('Authorization', isEmpty));
    });
  });

  group('VerboseWire', () {
    test('writes the request and the response', () async {
      container.next(MkAnswer.text(200, 'the reply'));
      final log = <Object?>[];
      final result = await Request(
        uri: await start(),
        method: HttpMethod.post,
        body: const TextBody('the question'),
        wire: const HttpWire(),
      ).through((origin) => VerboseWire(origin, log: log.add)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(log, hasLength(2));
      expect(log.first, allOf(contains('POST'), contains('the question')));
      expect(log.last, allOf(contains('200'), contains('the reply')));
    });

    test('writes a failure', () async {
      final log = <Object?>[];
      final token = CancelToken()..cancel();
      await Request(
        uri: Uri.parse('http://localhost/'),
        wire: const FakeWire(),
        cancelToken: token,
      ).through((origin) => VerboseWire(origin, log: log.add)).fetch();
      expect(log.last, contains('CancelledFailure'));
    });

    test('VerboseWire hides fields in the fragment and token headers', () async {
      final lines = <Object?>[];
      await Request(
        uri: Uri.parse('https://x.test/cb#access_token=SECRET&state=ok'),
        headers: Headers.of({'X-Auth-Token': 'SECRET2'}),
        wire: MkWire()..next(MkAnswer()),
      ).through(VerboseWire.decorator(log: lines.add)).fetch();
      final log = '${lines.first}';
      expect(log, isNot(contains('SECRET')));
      expect(log, contains('state=ok'));
    });

    test('VerboseWire hides the fields of a URI in a header value', () async {
      final lines = <Object?>[];
      final mock = MkWire()
        ..next(
          MkAnswer(
            status: 302,
            headers: Headers.of({
              'Location': 'myapp://cb?code=1&access_token=SECRET1#id_token=SECRET2&state=ok',
              'Link': '<https://u:SECRET3@x.test/p?page=2&token=SECRET4>; rel="next"',
            }),
          ),
        );
      await Request(
        uri: Uri.parse('https://x.test/login'),
        headers: Headers.of({'Referer': 'https://x.test/a?password=SECRET5&q=hello'}),
        wire: mock,
      ).through(VerboseWire.decorator(log: lines.add)).fetch();
      final log = lines.join('\n');
      expect(log, isNot(contains('SECRET')));
      expect(log, allOf(contains('code=1'), contains('state=ok'), contains('page=2'), contains('q=hello')));
      expect(log, contains('https://<hidden>@x.test/p'));
      expect(log, contains('rel="next"'));
    });

    test('VerboseWire does not change a header value with no URI fields', () async {
      final lines = <Object?>[];
      await Request(
        uri: Uri.parse('https://x.test/'),
        headers: Headers.of({'Accept': 'text/html; q=0.9', 'X-Note': 'why? because'}),
        wire: MkWire()..next(MkAnswer()),
      ).through(VerboseWire.decorator(log: lines.add)).fetch();
      expect(lines.first, allOf(contains('Accept: text/html; q=0.9'), contains('X-Note: why? because')));
    });

    test('VerboseWire ignores an error of the log', () async {
      final result = await Request(
        uri: base,
        wire: const FakeWire(),
      ).through(VerboseWire.decorator(log: (_) => throw StateError('log down'))).fetch();
      expect(result.valueOrNull?.status, 200);
    });

    test('VerboseWire with a negative maxBody does not change the result', () async {
      final lines = <Object?>[];
      final result = await Request(
        uri: base,
        wire: FakeWire(response: DefaultResponse.text(status: 200, body: 'body')),
      ).through(VerboseWire.decorator(log: lines.add, maxBody: -1)).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'body');
      expect(lines.last, contains('<4 more characters>'));
    });
  });
}
