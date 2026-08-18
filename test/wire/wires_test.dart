import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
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
}
