import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/src/wire/pause.dart' show jittered;
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

/// A wire that returns the given results in sequence and counts the calls.
final class _ScriptWire implements Wire {
  _ScriptWire(this.results);

  final List<Result<Response>> results;
  int calls = 0;

  @override
  Future<Result<Response>> send(Request request) async => results[calls++ % results.length];
}

/// A failure that the caller defines.
final class _RateLimitFailure extends HttpFailure {
  const _RateLimitFailure({this.retryable = true}) : super('The server refused the request rate.');

  @override
  final bool retryable;
}

/// A wire that changes a response with status 429 into a failure.
final class _RateLimitWire implements Wire {
  const _RateLimitWire(this.origin);

  final Wire origin;

  @override
  Future<Result<Response>> send(Request request) async => switch (await origin.send(request)) {
    Ok(:final value) when value.status == 429 => const Err(_RateLimitFailure()),
    final result => result,
  };
}

/// A wire that cancels a token after the origin returns.
final class _CancelAfterWire implements Wire {
  const _CancelAfterWire(this.origin, this.token);

  final Wire origin;
  final CancelToken token;

  @override
  Future<Result<Response>> send(Request request) async {
    final result = await origin.send(request);
    token.cancel();
    return result;
  }
}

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
      for (final (info, expected) in [
        ('token', 'token:'),
        ('jeff:', 'jeff:'),
        ('a:b:c%3Ad', 'a:b:c:d'),
        ('a:%3A', 'a::'),
      ]) {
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

    test('refuses a user name with an encoded colon, and sends nothing', () async {
      for (final info in ['corp%3Ajeff:pw', 'corp%3ajeff', '%3A:pw']) {
        final mock = MkWire()..next(MkAnswer());
        final request = Request(uri: Uri.parse('https://$info@x.test/'), wire: mock).through(BasicAuthWire.new);
        expect((await request.fetch()).failureOrNull, isA<InvalidRequestFailure>(), reason: info);
        expect((await request.stream()).failureOrNull, isA<InvalidRequestFailure>(), reason: info);
        expect(mock.queries, 0, reason: info);
      }
    });

    test('keeps an Authorization header, also for a user name with an encoded colon', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: Uri.parse('https://corp%3Ajeff:pw@x.test/'),
        headers: Headers.of({'Authorization': 'Bearer t'}),
        wire: mock,
      ).through(BasicAuthWire.new).fetch();
      expect(mock.take().valueOrNull, hasHeader('authorization', ['Bearer t']));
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

    test('VerboseWire hides a header name in any letter case', () async {
      final log = <Object?>[];
      await Request(
        uri: base,
        wire: const FakeWire(),
        headers: Headers.of({'x-secret': 'tok'}),
      ).through((origin) => VerboseWire(origin, log: log.add, hidden: {'X-Secret'})).fetch();
      expect(log.first, allOf(contains('<hidden>'), isNot(contains('tok'))));
    });

    test('VerboseWire hides secret fields', () async {
      final log = <Object?>[];
      final wire = FakeWire.handler(
        (_) => Ok(
          DefaultResponse.text(
            status: 200,
            body: '{"access_token":"tok-1","user":{"name":"a"}}',
            headers: Headers.of({'Content-Type': 'application/json'}),
          ),
        ),
      );
      await Request(
        uri: Uri.parse('https://api.test/token?api_key=k-1&page=2'),
        method: HttpMethod.post,
        wire: wire,
        body: FormBody({
          'grant_type': ['password'],
          'Password': ['hunter2'],
        }),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, allOf(contains('page=2'), contains('grant_type'), contains('"name":"a"')));
      for (final secret in ['k-1', 'hunter2', 'tok-1']) {
        expect(text, isNot(contains(secret)));
      }
      log.clear();
      await Request(
        uri: base,
        method: HttpMethod.post,
        wire: const FakeWire(),
        body: JsonBody({'token': 't-9'}),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      expect(log.first, isNot(contains('t-9')));
    });

    test('VerboseWire hides a secret field in each style of name', () async {
      final log = <Object?>[];
      final wire = FakeWire.handler(
        (_) => Ok(
          DefaultResponse.text(
            status: 200,
            body: '{"accessToken":"s-1","refreshToken":"s-2","idToken":"s-3","user":{"name":"a"}}',
            headers: Headers.of({'Content-Type': 'application/json'}),
          ),
        ),
      );
      await Request(
        uri: Uri.parse('https://api.test/login?Access-Token=s-4&page=2'),
        method: HttpMethod.post,
        wire: wire,
        body: JsonBody({'clientSecret': 's-5', 'PASSWORD': 's-6', 'sessionToken': 's-7', 'user': 'jeff'}),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, allOf(contains('page=2'), contains('jeff'), contains('"name":"a"')));
      for (final secret in ['s-1', 's-2', 's-3', 's-4', 's-5', 's-6', 's-7']) {
        expect(text, isNot(contains(secret)));
      }
    });

    test('VerboseWire hides the common API key headers', () async {
      final log = <Object?>[];
      await Request(
        uri: base,
        wire: const FakeWire(),
        headers: Headers.of({
          'X-Goog-Api-Key': 'h-1',
          'Api-Key': 'h-2',
          'X-Amz-Security-Token': 'h-3',
          'Private-Token': 'h-4',
          'X_API_KEY': 'h-5',
          'Accept': 'text/plain',
        }),
      ).through(VerboseWire.decorator(log: log.add)).fetch();
      final text = log.join('\n');
      expect(text, contains('Accept: text/plain'));
      for (final secret in ['h-1', 'h-2', 'h-3', 'h-4', 'h-5']) {
        expect(text, isNot(contains(secret)));
      }
    });
  });

  group('RetryWire', () {
    const fast = Duration(milliseconds: 10);

    test('sends again for a status that retryWhen selects', () async {
      container
        ..next(MkAnswer(status: 429))
        ..next(MkAnswer(status: 503))
        ..next(MkAnswer(status: 500), count: 5);
      final result = await Request(uri: await start(), wire: const HttpWire())
          .through(
            (origin) => RetryWire(
              origin,
              attempts: 5,
              delay: fast,
              jitter: Duration.zero,
              retryWhen: (result) => switch (result) {
                Ok(value: Response(status: 503 || 429)) => true,
                Ok() => false,
                Err(:final failure) => failure.retryable,
              },
            ),
          )
          .fetch();
      expect(result.valueOrNull?.status, 500);
      expect(container.queries, 3);
    });

    test('retryWhen can stop the retry of a server error', () async {
      container.next(MkAnswer(status: 500), count: 5);
      final result = await Request(uri: await start(), wire: const HttpWire())
          .through(
            (origin) => RetryWire(
              origin,
              delay: fast,
              jitter: Duration.zero,
              retryWhen: (result) => result.failureOrNull?.retryable ?? false,
            ),
          )
          .fetch();
      expect(result.valueOrNull?.status, 500);
      expect(container.queries, 1);
    });

    test('sends again after a retryable failure of the caller', () async {
      final script = _ScriptWire([
        const Err(_RateLimitFailure()),
        Ok(DefaultResponse(status: 200)),
      ]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(script.calls, 2);
    });

    test('does not send again after a failure of the caller that is not '
        'retryable', () async {
      final script = _ScriptWire(const [
        Err(_RateLimitFailure(retryable: false)),
      ]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.failureOrNull, isA<_RateLimitFailure>());
      expect(script.calls, 1);
    });

    test('gets the failure of a wire of the caller', () async {
      container
        ..next(MkAnswer(status: 429))
        ..next(MkAnswer());
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through(_RateLimitWire.new).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(container.queries, 2);
    });

    test('sends again after a server error by default', () async {
      container
        ..next(MkAnswer(status: 500), count: 2)
        ..next(MkAnswer.text(200, 'at last'));
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'at last');
      expect(container.queries, 3);
    });

    test('stops after the maximum number of attempts', () async {
      container.next(MkAnswer(status: 503), count: 5);
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => RetryWire(origin, attempts: 2, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 503);
      expect(container.queries, 2);
    });

    test('does not send again after a client error', () async {
      container.next(MkAnswer(status: 404), count: 5);
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 404);
      expect(container.queries, 1);
    });

    test('sends again after a connection failure', () async {
      final script = _ScriptWire([
        const Err(ConnectionFailure('down')),
        Ok(DefaultResponse(status: 200)),
      ]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(script.calls, 2);
    });

    test('does not send again a body that is not repeatable', () async {
      final script = _ScriptWire([
        const Err(ConnectionFailure('down')),
        Ok(DefaultResponse(status: 200)),
      ]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        body: const _OneTimeBody(),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(script.calls, 1);
    });

    test('does not send again after a cancellation', () async {
      final script = _ScriptWire([const Err(CancelledFailure())]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast, jitter: Duration.zero)).fetch();
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(script.calls, 1);
    });

    test('a cancellation stops the delay', () async {
      container.next(MkAnswer(status: 500), count: 5);
      final token = CancelToken();
      final watch = Stopwatch()..start();
      final pending = Request(uri: await start(), cancelToken: token, wire: const HttpWire())
          .through(
            (origin) => RetryWire(origin, delay: const Duration(seconds: 30)),
          )
          .fetch();
      Timer(const Duration(milliseconds: 300), token.cancel);
      final result = await pending;
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(container.queries, 1);
    });

    test('RetryWire discards the reply if retryWhen throws', () async {
      final wire = _TrackingWire(503);
      final result = await Request(
        uri: base,
        wire: wire,
      ).through(RetryWire.decorator(retryWhen: (_) => throw StateError('defect'))).stream();
      expect(result.failureOrNull, isA<UnexpectedFailure>());
      expect(wire.cancelled, isTrue);
    });

    test('has a default jitter of 100 ms', () {
      const wire = RetryWire(FakeWire());
      expect(wire.jitter, const Duration(milliseconds: 100));
      expect(RetryWire.defaultJitter, const Duration(milliseconds: 100));
    });

    test('uses a negative jitter as zero', () async {
      final script = _ScriptWire([
        const Err(ConnectionFailure('down')),
        Ok(DefaultResponse(status: 200)),
      ]);
      final result = await Request(uri: Uri.parse('http://localhost/'), wire: script)
          .through(
            RetryWire.decorator(
              delay: Duration.zero,
              jitter: const Duration(seconds: -30),
              random: _FixedRandom(_justBelowOne),
            ),
          )
          .fetch();
      expect(result.valueOrNull?.status, 200);
      expect(script.calls, 2);
    });

    test('adds the jitter to the delay before each new attempt', () async {
      final script = _ScriptWire([
        const Err(ConnectionFailure('down')),
        const Err(ConnectionFailure('down')),
        Ok(DefaultResponse(status: 200)),
      ]);
      final watch = Stopwatch()..start();
      final result = await Request(uri: Uri.parse('http://localhost/'), wire: script)
          .through(
            RetryWire.decorator(
              delay: Duration.zero,
              jitter: const Duration(milliseconds: 150),
              random: _FixedRandom(_justBelowOne),
            ),
          )
          .fetch();
      expect(result.valueOrNull?.status, 200);
      expect(script.calls, 3);
      expect(watch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 300)));
    });

    test('a cancellation stops the jitter', () async {
      final token = CancelToken();
      final script = _ScriptWire([const Err(ConnectionFailure('down'))]);
      final watch = Stopwatch()..start();
      final pending = Request(uri: Uri.parse('http://localhost/'), cancelToken: token, wire: script)
          .through(
            RetryWire.decorator(
              delay: Duration.zero,
              jitter: const Duration(seconds: 30),
              random: _FixedRandom(_justBelowOne),
            ),
          )
          .fetch();
      Timer(const Duration(milliseconds: 100), token.cancel);
      final result = await pending;
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(script.calls, 1);
    });
  });

  group('jittered', () {
    const delay = Duration(milliseconds: 500);
    const jitter = Duration(milliseconds: 100);

    test('adds zero for the lowest random value', () {
      expect(jittered(delay, jitter, _FixedRandom(0)), delay);
    });

    test('adds the full jitter for the highest random value', () {
      expect(jittered(delay, jitter, _FixedRandom(_justBelowOne)), delay + jitter);
    });

    test('adds a value between zero and the jitter', () {
      final random = Random(7);
      final seen = <Duration>{};
      for (var i = 0; i < 1000; i++) {
        final value = jittered(delay, jitter, random);
        expect(value.inMicroseconds, inInclusiveRange(delay.inMicroseconds, (delay + jitter).inMicroseconds));
        seen.add(value);
      }
      expect(seen.length, greaterThan(1), reason: 'the jitter must change');
    });

    test('adds nothing for a jitter of zero or less', () {
      final random = _FixedRandom(_justBelowOne);
      expect(jittered(delay, Duration.zero, random), delay);
      expect(jittered(delay, const Duration(milliseconds: -5), random), delay);
    });

    test('works with a jitter that is longer than 2^32 microseconds', () {
      const long = Duration(hours: 3);
      expect(jittered(Duration.zero, long, _FixedRandom(_justBelowOne)), long);
    });
  });

  group('BackoffWire', () {
    test('multiplies the delay by the factor, to the maximum', () {
      const wire = BackoffWire(FakeWire(), delay: Duration(milliseconds: 200), maxDelay: Duration(seconds: 1));
      expect([for (var n = 1; n <= 5; n++) wire.delayAfter(n).inMilliseconds], [200, 400, 800, 1000, 1000]);
    });

    test('does not overflow after many attempts', () {
      const wire = BackoffWire(FakeWire(), factor: 10, maxDelay: Duration(minutes: 5));
      expect(wire.delayAfter(10000), const Duration(minutes: 5));
    });

    test('gives zero for a maximum of zero or less', () {
      const wire = BackoffWire(FakeWire(), maxDelay: Duration(seconds: -1));
      expect(wire.delayAfter(3), Duration.zero);
    });

    test('has the defaults of the documentation', () {
      const wire = BackoffWire(FakeWire());
      expect([for (var n = 1; n <= 4; n++) wire.delayAfter(n).inMilliseconds], [200, 400, 800, 1600]);
      expect(wire.attempts, 5);
      expect(wire.jitter, RetryWire.defaultJitter);
    });

    test('sends again after a server error, and stops after the maximum', () async {
      final mock = MkWire()..next(MkAnswer(status: 503), count: 5);
      final result = await Request(
        uri: base,
        wire: mock,
      ).through(BackoffWire.decorator(attempts: 3, delay: Duration.zero, jitter: Duration.zero)).fetch();
      expect(result.valueOrNull?.status, 503);
      expect(mock.queries, 3);
    });

    test('uses retryWhen', () async {
      final mock = MkWire()..next(MkAnswer(status: 500), count: 5);
      final result = await Request(
        uri: base,
        wire: mock,
      ).through(BackoffWire.decorator(delay: Duration.zero, jitter: Duration.zero, retryWhen: (_) => false)).fetch();
      expect(result.valueOrNull?.status, 500);
      expect(mock.queries, 1);
    });

    test('does not send again a body that is not repeatable', () async {
      final script = _ScriptWire([
        const Err(ConnectionFailure('down')),
        Ok(DefaultResponse(status: 200)),
      ]);
      final result = await Request(
        uri: base,
        body: const _OneTimeBody(),
        wire: script,
      ).through(BackoffWire.decorator(delay: Duration.zero, jitter: Duration.zero)).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(script.calls, 1);
    });

    test('adds the jitter to each delay', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 503), count: 2)
        ..next(MkAnswer());
      final watch = Stopwatch()..start();
      final result = await Request(uri: base, wire: mock)
          .through(
            BackoffWire.decorator(
              delay: Duration.zero,
              jitter: const Duration(milliseconds: 150),
              random: _FixedRandom(_justBelowOne),
            ),
          )
          .fetch();
      expect(result.valueOrNull?.status, 200);
      expect(watch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 300)));
    });

    test('a cancellation stops the delay', () async {
      final token = CancelToken();
      final script = _ScriptWire([const Err(ConnectionFailure('down'))]);
      final watch = Stopwatch()..start();
      final pending = Request(
        uri: base,
        cancelToken: token,
        wire: script,
      ).through(BackoffWire.decorator(delay: const Duration(seconds: 30))).fetch();
      Timer(const Duration(milliseconds: 100), token.cancel);
      final result = await pending;
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(script.calls, 1);
    });

    test('removes its cancel listener after each pause', () async {
      // CancelToken binds each listener to the zone of the call. A listener
      // that stays on the token runs in this zone when the token is cancelled.
      var runs = 0;
      final zone = Zone.current.fork(
        specification: ZoneSpecification(
          run: <R>(self, parent, zone, f) {
            runs++;
            return parent.run(zone, f);
          },
          runUnary: <R, T>(self, parent, zone, f, T arg) {
            runs++;
            return parent.runUnary(zone, f, arg);
          },
        ),
      );
      final token = CancelToken();
      final mock = MkWire()
        ..next(MkAnswer(status: 503), count: 3)
        ..next(MkAnswer());
      final result = await zone.run(
        () => Request(
          uri: base,
          wire: mock,
          cancelToken: token,
        ).through(BackoffWire.decorator(delay: const Duration(milliseconds: 1), jitter: Duration.zero)).fetch(),
      );
      expect(result.valueOrNull?.status, 200);
      final before = runs;
      token.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runs - before, 0, reason: 'a pause left a listener on the token');
    });

    test('discards the streamed reply if retryWhen throws', () async {
      final wire = _TrackingWire(503);
      final result = await Request(
        uri: base,
        wire: wire,
      ).through(BackoffWire.decorator(retryWhen: (_) => throw StateError('defect'))).stream();
      expect(result.failureOrNull, isA<UnexpectedFailure>());
      expect(wire.cancelled, isTrue);
    });
  });

  group('OneMinuteWire', () {
    late ServerSocket silent;
    late Uri silentHome;
    final sockets = <Socket>[];

    setUp(() async {
      silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      silent.listen(sockets.add);
      silentHome = Uri.parse('http://127.0.0.1:${silent.port}/');
    });

    tearDown(() async {
      for (final socket in sockets) {
        socket.destroy();
      }
      sockets.clear();
      await silent.close();
    });

    test('passes a fast request', () async {
      container.next(MkAnswer());
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through(OneMinuteWire.new).fetch();
      expect(result.valueOrNull?.status, 200);
    });

    test('stops a slow request with a TimeoutFailure', () async {
      final result = await Request(uri: silentHome, wire: const HttpWire())
          .through(
            (origin) => OneMinuteWire(origin, limit: const Duration(milliseconds: 200)),
          )
          .fetch();
      expect(result.failureOrNull, isA<TimeoutFailure>());
    });

    test('keeps the cancellation of the caller', () async {
      final token = CancelToken();
      final pending = Request(
        uri: silentHome,
        cancelToken: token,
        wire: const HttpWire(),
      ).through(OneMinuteWire.new).fetch();
      Timer(const Duration(milliseconds: 200), token.cancel);
      expect((await pending).failureOrNull, isA<CancelledFailure>());
    });

    final slow = FakeWire.handler((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return Ok(DefaultResponse(status: 200));
    });

    test('stops a wire that ignores the cancel token', () async {
      final watch = Stopwatch()..start();
      final result = await Request(
        uri: base,
        wire: slow,
      ).through(OneMinuteWire.decorator(limit: const Duration(milliseconds: 20))).fetch();
      expect(result.failureOrNull, isA<TimeoutFailure>());
      expect(watch.elapsedMilliseconds, lessThan(250));
    });

    test('a cancel of the caller stops a wire that ignores the token', () async {
      final token = CancelToken();
      final pending = Request(uri: base, wire: slow, cancelToken: token).through(OneMinuteWire.new).fetch();
      Timer(const Duration(milliseconds: 10), token.cancel);
      expect((await pending).failureOrNull, isA<CancelledFailure>());
    });

    test('discards a stream that arrives after the limit', () async {
      final released = Completer<void>();
      final delayed = FakeWire.handler((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return Ok(DefaultResponse(status: 200));
      });
      final result = await Request(
        uri: base,
        wire: _Streaming(delayed, released),
      ).through(OneMinuteWire.decorator(limit: const Duration(milliseconds: 20))).stream();
      expect(result.failureOrNull, isA<TimeoutFailure>());
      await released.future.timeout(const Duration(seconds: 2));
    });

    test('OneMinuteWire.stream removes its token listener at the limit, also for a body that nobody reads', () async {
      // CancelToken.onCancel binds each listener to the zone of the call. Thus
      // a listener that stays on the token runs in this zone when the caller
      // cancels the token. Count the callbacks that run in the zone.
      var runs = 0;
      final zone = Zone.current.fork(
        specification: ZoneSpecification(
          run: <R>(self, parent, zone, f) {
            runs++;
            return parent.run(zone, f);
          },
        ),
      );
      final outer = CancelToken();
      final endless = StreamController<List<int>>();
      final reply = await zone.run(
        () => Request(
          uri: base,
          wire: _Endless(endless.stream),
          cancelToken: outer,
        ).through(OneMinuteWire.decorator(limit: const Duration(milliseconds: 20))).stream(),
      );
      expect(reply.valueOrNull?.status, 200);
      // Do not read the body. Wait until the limit ends.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final before = runs;
      outer.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runs - before, 0, reason: 'a listener of the caller token is still there');
    });
  });

  group('AutoRedirectingWire', () {
    const manual = HttpWire(followRedirects: false);
    MkAnswer redirect(String location) => MkAnswer(
      status: 302,
      reason: 'Found',
      headers: Headers.of({'Location': location}),
    );

    test('follows a relative redirect', () async {
      container
        ..next(redirect('/next?a=1'))
        ..next(MkAnswer.text(200, 'arrived'));
      final result = await Request(
        uri: (await start()).appendPath('first'),
        wire: manual,
      ).through(AutoRedirectingWire.new).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'arrived');
      expect(container.take().valueOrNull, hasPath('/first'));
      expect(
        container.take().valueOrNull,
        allOf(hasPath('/next'), hasQuery('a', ['1'])),
      );
    });

    for (final (location, from, to) in [
      ('https:login', 'https://a.test/x/y', 'https://a.test/x/login'),
      ('https:/login?q=1', 'https://a.test/x/y', 'https://a.test/login?q=1'),
      ('HTTPS:login', 'https://a.test/x/y', 'https://a.test/x/login'),
      (' /login ', 'https://a.test/x/y', 'https://a.test/login'),
      ('https:///b.test/z', 'https://a.test/x/y', 'https://b.test/z'),
      ('https:b.test/z', 'http://a.test/x/y', 'https://b.test/z'),
      ('https:\\\\b.test/z', 'http://a.test/x/y', 'https://b.test/z'),
    ]) {
      test('reads the Location "$location" as a browser does', () async {
        final mock = MkWire()
          ..next(redirect(location), condition: hasPath(Uri.parse(from).path))
          ..next(MkAnswer.text(200, 'arrived'));
        final result = await Request(uri: Uri.parse(from), wire: mock).through(AutoRedirectingWire.new).fetch();
        expect(result.valueOrNull?.text.valueOrNull, 'arrived');
        mock.take();
        expect(mock.take().valueOrNull?.uri, Uri.parse(to));
      });
    }

    test('does not follow a Location with the scheme of the request and no host after //', () async {
      final mock = MkWire()..next(redirect('https://'));
      final result = await Request(
        uri: Uri.parse('https://a.test/x'),
        wire: mock,
      ).through(AutoRedirectingWire.new).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(mock.queries, 1);
    });

    for (final location in ['//', '///x', 'https://a.test:99999/x', 'https://:443/x']) {
      test('gives the reply of a Location that a transport cannot send: "$location"', () async {
        final mock = MkWire()
          ..next(redirect(location))
          ..next(MkAnswer.text(200, 'followed'));
        final result = await Request(
          uri: Uri.parse('https://a.test/x'),
          wire: mock,
        ).through(AutoRedirectingWire.new).fetch();
        expect(result.valueOrNull?.status, 302);
        expect(result.valueOrNull?.headers.first('location'), location);
        expect(mock.queries, 1);
      });
    }

    test('stops at the maximum number of redirects', () async {
      container.next(redirect('/again'), count: 10);
      final result = await Request(
        uri: await start(),
        wire: manual,
      ).through((origin) => AutoRedirectingWire(origin, maxRedirects: 2)).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(container.queries, 3);
    });

    test('returns a redirect that has no location', () async {
      container.next(MkAnswer(status: 301));
      final result = await Request(
        uri: await start(),
        wire: manual,
      ).through(AutoRedirectingWire.new).fetch();
      expect(result.valueOrNull?.status, 301);
      expect(container.queries, 1);
    });

    test('does not follow a redirect after a cancellation', () async {
      container
        ..next(redirect('/next'))
        ..next(MkAnswer());
      final token = CancelToken();
      final result = await Request(
        uri: await start(),
        wire: manual,
        cancelToken: token,
      ).through((origin) => _CancelAfterWire(origin, token)).through(AutoRedirectingWire.new).fetch();
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(container.queries, 1);
    });

    test('AutoRedirectingWire removes Content-Encoding when a 303 drops the body', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 303, headers: Headers.of({'Location': '/b'})))
        ..next(MkAnswer());
      await Request(
        uri: base,
        method: HttpMethod.post,
        body: const TextBody('x'),
        headers: Headers.of({'Content-Encoding': 'gzip'}),
        wire: mock,
      ).through(AutoRedirectingWire.decorator()).fetch();
      mock.take();
      final second = mock.take().valueOrNull!;
      expect(second.method, HttpMethod.get);
      expect(second.headers.contains('content-encoding'), isFalse);
    });

    test('AutoRedirectingWire gives the reply of a redirect to an app scheme', () async {
      final mock = MkWire()..next(MkAnswer(status: 302, headers: Headers.of({'Location': 'myapp://cb?code=42'})));
      final result = await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(result.valueOrNull?.headers.first('location'), 'myapp://cb?code=42');
      expect(mock.queries, 1);
    });

    test('AutoRedirectingWire gives the reply of a redirect from https to http', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 307, headers: Headers.of({'Location': 'http://api.test/b'})))
        ..next(MkAnswer());
      final result = await Request(
        uri: base,
        method: HttpMethod.post,
        body: const TextBody('secret'),
        wire: mock,
      ).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 307);
      expect(mock.queries, 1);
    });

    test('AutoRedirectingWire follows a redirect from https to http if allowed', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': 'HTTP://api.test/b'})))
        ..next(MkAnswer.text(200, 'plain'));
      final result = await Request(
        uri: base,
        wire: mock,
      ).through(AutoRedirectingWire.decorator(allowDowngrade: true)).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'plain');
      mock.take();
      expect(mock.take().valueOrNull?.uri.toString(), 'http://api.test/b');
    });

    test('AutoRedirectingWire follows a redirect from http to https', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 301, headers: Headers.of({'Location': 'https://api.test/b'})))
        ..next(MkAnswer.text(200, 'secure'));
      final result = await Request(
        uri: Uri.parse('http://api.test/a'),
        wire: mock,
      ).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secure');
      expect(mock.queries, 2);
    });

    test('AutoRedirectingWire does not send the fragment of the Location', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': '/b#frag'})))
        ..next(MkAnswer());
      await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      mock.take();
      expect(mock.take().valueOrNull?.uri.toString(), 'https://api.test/b');
    });

    test('AutoRedirectingWire does not follow a reply with two Location headers', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(
            status: 302,
            headers: Headers.of({
              'Location': ['/a', 'https://other.test/b'],
            }),
          ),
        )
        ..next(MkAnswer.text(200, 'followed'));
      final result = await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(result.valueOrNull?.headers.values('location'), ['/a', 'https://other.test/b']);
      expect(mock.queries, 1);
    });

    group('with a token wire', () {
      late MkWire mock;
      late Api api;

      setUp(() {
        mock = MkWire();
        api = Api(
          base: base,
          wire: mock,
        ).through(AutoRedirectingWire.decorator()).through(TokenAuthWire.decorator(token: () => const Ok('secret')));
      });

      MkQuery last() => mock.takeAll(answer: anything).valueOrNull!.last;

      test('removes credentials for a redirect to a different origin', () async {
        mock
          ..next(
            MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
            condition: hasPath('/a'),
          )
          ..next(MkAnswer());
        await api.get('a', headers: Headers.of({'Cookie': 'id=1'}));
        final hop = last();
        expect(hop.uri.host, 'other.test');
        expect(hop, allOf(hasHeader('authorization', isEmpty), hasHeader('cookie', isEmpty)));
      });

      test('removes API key headers for a redirect to a different origin', () async {
        mock
          ..next(
            MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
            condition: hasPath('/a'),
          )
          ..next(MkAnswer());
        await api.get('a', headers: Headers.of({'X-Api-Key': 'key', 'x-goog-api-key': 'key', 'X-Trace': 't'}));
        final hop = last();
        expect(hop.uri.host, 'other.test');
        expect(
          hop,
          allOf(hasHeader('x-api-key', isEmpty), hasHeader('x-goog-api-key', isEmpty), hasHeader('x-trace', ['t'])),
        );
      });

      test('removes the extra credential headers for a redirect to a different origin', () async {
        final custom = Api(
          base: base,
          wire: mock,
          headers: Headers.of({'X-Tenant-Secret': 's'}),
        ).through(AutoRedirectingWire.decorator(extraCredentialHeaders: {'x-tenant-secret'}));
        mock
          ..next(
            MkAnswer(status: 302, headers: Headers.of({'Location': 'https://other.test/x'})),
            condition: hasPath('/a'),
          )
          ..next(MkAnswer());
        await custom.get('a');
        expect(last(), hasHeader('x-tenant-secret', isEmpty));
      });

      test('keeps API key headers for a redirect to the same origin', () async {
        mock
          ..next(MkAnswer(status: 302, headers: Headers.of({'Location': '/b'})), condition: hasPath('/a'))
          ..next(MkAnswer());
        await api.get('a', headers: Headers.of({'X-Api-Key': 'key'}));
        expect(last(), hasHeader('x-api-key', ['key']));
      });

      test('keeps credentials for a redirect to the same origin', () async {
        mock
          ..next(MkAnswer(status: 302, headers: Headers.of({'Location': '/b'})), condition: hasPath('/a'))
          ..next(MkAnswer());
        await api.get('a');
        expect(last(), hasHeader('authorization', ['Bearer secret']));
      });

      test('a 303 reply changes a POST to a GET without a body', () async {
        mock
          ..next(MkAnswer(status: 303, headers: Headers.of({'Location': '/done'})), condition: hasPath('/post'))
          ..next(MkAnswer());
        await api.post('post', body: JsonBody({'a': 1}));
        final hop = last();
        expect(
          hop,
          allOf(hasMethod('GET'), hasPath('/done'), hasBodyBytes(isEmpty), hasHeader('content-type', isEmpty)),
        );
      });

      test('a 307 reply keeps the method and the body', () async {
        mock
          ..next(MkAnswer(status: 307, headers: Headers.of({'Location': '/again'})), condition: hasPath('/post'))
          ..next(MkAnswer());
        await api.post('post', body: JsonBody({'a': 1}));
        expect(last(), allOf(hasMethod('POST'), hasJson({'a': 1})));
      });

      test('a 303 reply can follow with a body that is not repeatable', () async {
        mock
          ..next(MkAnswer(status: 303, headers: Headers.of({'Location': '/done'})), condition: hasPath('/upload'))
          ..next(MkAnswer.text(200, 'done'));
        final result = await api.post('upload', body: StreamBody(Stream.value([1])));
        expect(result.valueOrNull?.text.valueOrNull, 'done');
      });
    });

    test('AutoRedirectingWire does not follow a 304', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 304, headers: Headers.of({'Location': '/other'})))
        ..next(MkAnswer.text(200, 'followed'));
      final result = await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 304);
      expect(mock.unused, 1);
    });
  });

  group('TrustedWire', () {
    late HttpServer secure;
    late Uri secureHome;

    setUp(() async {
      final context = SecurityContext()
        ..useCertificateChain('test/fixtures/cert.pem')
        ..usePrivateKey('test/fixtures/key.pem');
      secure = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      secure.listen((request) {
        request.response.write('secret');
        unawaited(request.response.close());
      });
      secureHome = Uri.parse('https://127.0.0.1:${secure.port}/');
    });

    tearDown(() => secure.close(force: true));

    test('a certificate that is not valid gives a failure', () async {
      final result = await Request(uri: secureHome, wire: const HttpWire()).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
    });

    test('accepts a certificate that is not valid', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(TrustedWire.new).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });
  });

  group('HttpsOnlyWire', () {
    Future<Result<Response>> send(String address, {bool allowLoopback = false, MkWire? wire}) => Request(
      uri: Uri.parse(address),
      wire: wire ?? (MkWire()..next(MkAnswer.text(200, 'sent'))),
    ).through(HttpsOnlyWire.decorator(allowLoopback: allowLoopback)).fetch();

    test('sends a request that uses https', () async {
      final mock = MkWire()..next(MkAnswer.text(200, 'sent'));
      final result = await send('HTTPS://api.test/a', wire: mock);
      expect(result.valueOrNull?.text.valueOrNull, 'sent');
      expect(mock.queries, 1);
    });

    test('refuses a request that uses http, and sends nothing', () async {
      final mock = MkWire()..next(MkAnswer());
      final result = await Request(
        uri: Uri.parse('http://api.test/users'),
        wire: mock,
      ).through(HttpsOnlyWire.new).through(TokenAuthWire.decorator(token: () => const Ok('SECRET'))).fetch();
      expect(result.failureOrNull, isA<InsecureRequestFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
      expect(mock.queries, 0);
    });

    test('refuses a stream that uses http', () async {
      final mock = MkWire()..next(MkAnswer());
      final result = await Request(uri: Uri.parse('http://api.test'), wire: mock).through(HttpsOnlyWire.new).stream();
      expect(result.failureOrNull, isA<InsecureRequestFailure>());
      expect(mock.queries, 0);
    });

    test('refuses http to this computer by default', () async {
      final result = await send('http://localhost:8080/');
      expect(result.failureOrNull, isA<InsecureRequestFailure>());
    });

    test('sends http to a loopback address if allowed', () async {
      for (final address in [
        'http://localhost:8080/',
        'http://LocalHost/',
        'http://127.0.0.1/',
        'http://127.1.2.3:9000/',
        'http://[::1]:8080/',
        'http://[0:0:0:0:0:0:0:1]/',
        'http://[::ffff:127.0.0.1]/',
      ]) {
        final result = await send(address, allowLoopback: true);
        expect(result.valueOrNull?.text.valueOrNull, 'sent', reason: address);
      }
    });

    test('refuses http to a different host, also if loopback is allowed', () async {
      for (final address in [
        'http://api.test/',
        'http://api.localhost/',
        'http://localhost.example.com/',
        'http://128.0.0.1/',
        'http://[::2]/',
        'http://[::ffff:10.0.0.1]/',
        'ftp://localhost/',
      ]) {
        final result = await send(address, allowLoopback: true);
        expect(result.failureOrNull, isA<InsecureRequestFailure>(), reason: address);
      }
    });

    test('refuses a redirect from https to http inside AutoRedirectingWire', () async {
      final mock = MkWire()
        ..next(MkAnswer(status: 307, headers: Headers.of({'Location': 'http://api.test/b'})))
        ..next(MkAnswer());
      final result = await Request(
        uri: base,
        method: HttpMethod.post,
        body: const TextBody('secret'),
        wire: mock,
      ).through(HttpsOnlyWire.new).through(AutoRedirectingWire.decorator(allowDowngrade: true)).fetch();
      expect(result.failureOrNull, isA<InsecureRequestFailure>());
      expect(mock.queries, 1);
    });

    test('isActive is true only while the wire sends', () async {
      final markers = _Markers();
      expect(HttpsOnlyWire.isActive, isFalse);
      await Request(uri: base, wire: markers).through(HttpsOnlyWire.new).fetch();
      expect(markers.httpsOnly, isTrue);
      expect(markers.pinned, isFalse);
      expect(HttpsOnlyWire.isActive, isFalse);
      await Request(uri: base, wire: markers).fetch();
      expect(markers.httpsOnly, isFalse);
    });

    test('isActive is true for each stream of the wire', () async {
      final markers = _Markers();
      await Request(uri: base, wire: markers).through(HttpsOnlyWire.new).stream();
      expect(markers.httpsOnly, isTrue);
    });
  });

  group('PinnedWire', () {
    late HttpServer secure;
    late Uri secureHome;
    late int served;
    List<int> fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

    setUp(() async {
      served = 0;
      final context = SecurityContext()
        ..useCertificateChain('test/fixtures/cert.pem')
        ..usePrivateKey('test/fixtures/key.pem');
      secure = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      secure.listen((request) {
        served++;
        request.response.write('secret');
        unawaited(request.response.close());
      });
      secureHome = Uri.parse('https://127.0.0.1:${secure.port}/');
    });

    tearDown(() => secure.close(force: true));

    test('accepts a server with a pinned certificate', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(PinnedWire.decorator(certificates: [fixture('cert.pem')])).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('streams from a server with a pinned certificate', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through((origin) => PinnedWire(origin, certificates: [fixture('cert.pem')])).stream();
      final text = await result.flatMap((reply) => reply.read());
      expect(text.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('accepts a server if one of the pins is its certificate', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem'), fixture('cert.pem')])).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('refuses a server whose certificate is not pinned, before it sends the request', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
        headers: Headers.of({'Authorization': 'Bearer SECRET'}),
      ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(served, 0);
    });

    test('a TrustedWire that wraps it does not remove the pins', () async {
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).through(TrustedWire.new).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(served, 0);
    });

    test('a TrustedWire inside it does not remove the pins, and sends nothing', () async {
      final pins = PinnedWire.decorator(certificates: [fixture('other_cert.pem')]);
      final sent = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(TrustedWire.new).through(pins).fetch();
      expect(sent.failureOrNull, isA<InvalidRequestFailure>());
      final streamed = await Request(
        uri: secureHome,
        wire: const HttpWire(),
      ).through(TrustedWire.new).through(pins).stream();
      expect(streamed.failureOrNull, isA<InvalidRequestFailure>());
      expect(served, 0);
    });

    test('keeps a copy of the certificates', () async {
      final bytes = fixture('cert.pem');
      final decorator = PinnedWire.decorator(certificates: [bytes]);
      bytes.fillRange(0, bytes.length, 0);
      final result = await Request(uri: secureHome, wire: const HttpWire()).through(decorator).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('refuses a request that uses http, and sends nothing', () async {
      final mock = MkWire()..next(MkAnswer());
      final result = await Request(
        uri: Uri.parse('http://api.test'),
        wire: mock,
      ).through(PinnedWire.decorator(certificates: [fixture('cert.pem')])).fetch();
      expect(result.failureOrNull, isA<InsecureRequestFailure>());
      expect(mock.queries, 0);
    });

    test('gives a failure for pins that are not certificates, and sends nothing', () async {
      final mock = MkWire()..next(MkAnswer());
      for (final certificates in [
        <List<int>>[],
        [utf8.encode('not a certificate')],
      ]) {
        final result = await Request(
          uri: base,
          wire: mock,
        ).through(PinnedWire.decorator(certificates: certificates)).fetch();
        expect(result.failureOrNull, isA<InvalidRequestFailure>(), reason: '$certificates');
      }
      expect(mock.queries, 0);
    });

    test('sets isActive of PinnedWire and HttpsOnlyWire while it sends', () async {
      final markers = _Markers();
      final pins = PinnedWire.decorator(certificates: [fixture('cert.pem')]);
      await Request(uri: base, wire: markers).through(pins).fetch();
      expect(markers.pinned, isTrue);
      expect(markers.httpsOnly, isTrue);
      expect(PinnedWire.isActive, isFalse);
      expect(HttpsOnlyWire.isActive, isFalse);
    });

    test('a transport that follows redirects by itself sends nothing inside it', () async {
      // The pins trust the certificate of the server. HttpsOnlyWire needs a
      // TrustedWire for it.
      for (final (decorator, trusted) in <(WireDecorator, bool)>[
        (PinnedWire.decorator(certificates: [fixture('cert.pem')]), false),
        (HttpsOnlyWire.decorator(), true),
      ]) {
        var request = Request(uri: secureHome, wire: const HttpWire(followRedirects: true));
        if (trusted) request = request.through(TrustedWire.new);
        final result = await request.through(decorator).fetch();
        expect(result.failureOrNull, isA<InvalidRequestFailure>());
        expect(result.failureOrNull?.message, contains('AutoRedirectingWire'));
      }
      expect(served, 0);
      // Without these wires, the transport sends.
      final result = await Request(
        uri: secureHome,
        wire: const HttpWire(followRedirects: true),
      ).through(TrustedWire.new).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('gives a failure if configure throws, and sends nothing', () async {
      final result = await Request(uri: secureHome, wire: const HttpWire())
          .through(
            PinnedWire.decorator(
              certificates: [fixture('cert.pem')],
              configure: (_) => throw StateError('no key'),
            ),
          )
          .fetch();
      expect(result.failureOrNull, isA<InvalidRequestFailure>());
      expect(result.failureOrNull?.cause, isA<StateError>());
      expect(served, 0);
    });

    test('configure adds a client certificate', () async {
      final context = SecurityContext()
        ..useCertificateChain('test/fixtures/cert.pem')
        ..usePrivateKey('test/fixtures/key.pem')
        ..setTrustedCertificates('test/fixtures/cert.pem');
      final mutual = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
        requestClientCertificate: true,
      );
      addTearDown(() => mutual.close(force: true));
      mutual.listen((request) {
        request.response.write(request.certificate?.subject ?? 'none');
        unawaited(request.response.close());
      });
      Future<String?> fetch({void Function(SecurityContext context)? configure}) async {
        final pins = PinnedWire.decorator(certificates: [fixture('cert.pem')], configure: configure);
        final address = Uri.parse('https://127.0.0.1:${mutual.port}/');
        final result = await Request(uri: address, wire: const HttpWire()).through(pins).fetch();
        return result.valueOrNull?.text.valueOrNull;
      }

      expect(await fetch(), 'none');
      final subject = await fetch(
        configure: (context) {
          context
            ..useCertificateChain('test/fixtures/cert.pem')
            ..usePrivateKey('test/fixtures/key.pem');
        },
      );
      expect(subject, contains('localhost'));
    });

    test('refuses an HttpClient with a SecurityContext of its own, and sends nothing', () async {
      for (final catches in [false, true]) {
        final result = await Request(
          uri: secureHome,
          wire: _OwnContextWire(secureHome, catches: catches),
        ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).fetch();
        expect(result.failureOrNull, isA<InvalidRequestFailure>(), reason: 'catches: $catches');
        expect(result.failureOrNull?.message, contains('configure'));
      }
      expect(served, 0);
    });

    group('httpClient', () {
      setUp(() {
        HttpOverrides.global = _AcceptAll();
        addTearDown(() => HttpOverrides.global = null);
      });

      Future<Object> get(HttpClient client) async {
        try {
          final response = await (await client.getUrl(secureHome)).close();
          return await utf8.decodeStream(response);
        } on Object catch (error) {
          return error;
        } finally {
          client.close(force: true);
        }
      }

      test('trusts only the pins, also under an HttpOverrides.global that accepts each certificate', () async {
        // The global overrides make a plain client accept the server.
        expect(await get(HttpClient()), 'secret');
        final other = PinnedWire.httpClient(certificates: [fixture('other_cert.pem')]);
        expect(await get(other.valueOrNull!), isA<HandshakeException>());
        expect(served, 1);
        final pinned = PinnedWire.httpClient(certificates: [fixture('cert.pem')]);
        expect(await get(pinned.valueOrNull!), 'secret');
      });

      test('a PinnedWire ignores an HttpOverrides.global that accepts each certificate', () async {
        final result = await Request(
          uri: secureHome,
          wire: const HttpWire(),
        ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).fetch();
        expect(result.failureOrNull, isA<ConnectionFailure>());
        expect(served, 0);
      });

      test('gives a failure for pins that are not valid, or a configure that throws', () {
        expect(PinnedWire.httpClient(certificates: []).failureOrNull, isA<InvalidRequestFailure>());
        expect(
          PinnedWire.httpClient(certificates: [utf8.encode('not a certificate')]).failureOrNull,
          isA<InvalidRequestFailure>(),
        );
        expect(
          PinnedWire.httpClient(
            certificates: [fixture('cert.pem')],
            configure: (_) => throw StateError('no key'),
          ).failureOrNull,
          isA<InvalidRequestFailure>(),
        );
      });
    });
  });

  group('BodyLimitWire', () {
    test('BodyLimitWire refuses a large body', () async {
      final mock = MkWire()
        ..next(MkAnswer(body: List.filled(10, 1)), count: 3)
        ..next(MkAnswer(body: List.filled(3, 1)));
      Request request() => Request(uri: base, wire: mock).through(BodyLimitWire.decorator(maxBytes: 5));
      expect((await request().fetch()).failureOrNull, isA<BodyTooLargeFailure>());
      final chunks = Stream.fromIterable([
        [1, 2, 3],
        [4, 5, 6],
      ]);
      final reply = StreamedResponse(status: 200, body: chunks);
      expect((await reply.read(maxBytes: 5)).failureOrNull, isA<BodyTooLargeFailure>());
      const known = StreamedResponse(status: 200, body: Stream.empty(), length: 100);
      expect((await known.read(maxBytes: 5)).failureOrNull, isA<BodyTooLargeFailure>());
      expect((await request().stream()).failureOrNull, isA<BodyTooLargeFailure>());
    });

    test('BodyLimitWire stream gives an error event at the limit', () async {
      const origin = _ChunkWire([
        [1, 2, 3],
        [4, 5, 6],
      ]);
      final reply = (await const BodyLimitWire(
        origin,
        maxBytes: 5,
      ).stream(Request(uri: base, wire: origin))).valueOrNull!;
      expect((await reply.read()).failureOrNull, isA<BodyTooLargeFailure>());
      final small = (await const BodyLimitWire(
        origin,
        maxBytes: 6,
      ).stream(Request(uri: base, wire: origin))).valueOrNull!;
      expect((await small.read()).valueOrNull?.bytes, [1, 2, 3, 4, 5, 6]);
    });
  });
}

/// A wire that records whether it runs inside the MITM wires.
final class _Markers implements StreamWire {
  bool? httpsOnly;
  bool? pinned;

  @override
  Future<Result<Response>> send(Request request) async {
    httpsOnly = HttpsOnlyWire.isActive;
    pinned = PinnedWire.isActive;
    return Ok(DefaultResponse(status: 200));
  }

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    httpsOnly = HttpsOnlyWire.isActive;
    pinned = PinnedWire.isActive;
    return const Ok(StreamedResponse(status: 200, body: Stream.empty()));
  }
}

/// A wire that sends with an `HttpClient` that has a `SecurityContext` of
/// its own, which accepts each certificate.
///
/// If [catches] is `true`, the wire changes an error into a failure.
final class _OwnContextWire implements Wire {
  const _OwnContextWire(this.address, {required this.catches});

  final Uri address;
  final bool catches;

  @override
  Future<Result<Response>> send(Request request) async {
    try {
      final client = HttpClient(context: SecurityContext())..badCertificateCallback = (_, _, _) => true;
      try {
        final response = await (await client.getUrl(address)).close();
        final bytes = await response.fold<List<int>>([], (all, part) => all..addAll(part));
        return Ok(DefaultResponse(status: response.statusCode, bytes: bytes));
      } finally {
        client.close(force: true);
      }
    } on Object catch (error) {
      if (!catches) rethrow;
      return Err(ConnectionFailure('$error', cause: error));
    }
  }
}

/// Overrides that make each `HttpClient` accept each certificate.
final class _AcceptAll extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..badCertificateCallback = (_, _, _) => true;
}

final class _OneTimeBody extends RequestBody {
  const _OneTimeBody();

  @override
  bool get repeatable => false;

  @override
  Result<EncodedBody> encode() => const Ok(EncodedBody.bytes([1]));
}

/// A wire that gives the response of [origin] as a stream whose
/// cancellation completes [released].
final class _Streaming implements StreamWire {
  const _Streaming(this.origin, this.released);

  final Wire origin;
  final Completer<void> released;

  @override
  Future<Result<Response>> send(Request request) => origin.send(request);

  @override
  Future<Result<StreamedResponse>> stream(Request request) => origin
      .send(request)
      .map(
        (response) => StreamedResponse(
          status: response.status,
          body: StreamController<List<int>>(
            onCancel: () {
              if (!released.isCompleted) released.complete();
            },
          ).stream,
        ),
      );
}

/// A stream wire that gives status 200 and [body], which does not end.
final class _Endless implements StreamWire {
  const _Endless(this.body);

  final Stream<List<int>> body;

  @override
  Future<Result<Response>> send(Request request) async => Ok(DefaultResponse(status: 200));

  @override
  Future<Result<StreamedResponse>> stream(Request request) async => Ok(StreamedResponse(status: 200, body: body));
}

/// A stream wire whose reply body records whether a listener cancelled it.
final class _TrackingWire implements StreamWire {
  _TrackingWire(this.status);

  final int status;
  var cancelled = false;

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    return Ok(StreamedResponse(status: status, body: body.stream));
  }
}

final class _ChunkWire implements StreamWire {
  const _ChunkWire(this.chunks);

  final List<List<int>> chunks;

  @override
  Future<Result<Response>> send(Request request) async => Ok(DefaultResponse(status: 200));

  @override
  Future<Result<StreamedResponse>> stream(Request request) async =>
      Ok(StreamedResponse(status: 200, body: Stream.fromIterable(chunks)));
}

/// The highest value that [Random.nextDouble] can return.
const double _justBelowOne = 1 - 1 / (1 << 53);

/// A [Random] that always returns the same double.
final class _FixedRandom implements Random {
  _FixedRandom(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  int nextInt(int max) => throw UnimplementedError();
}
