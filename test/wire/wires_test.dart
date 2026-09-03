import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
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
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
      ).through(_RateLimitWire.new).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'at last');
      expect(container.queries, 3);
    });

    test('stops after the maximum number of attempts', () async {
      container.next(MkAnswer(status: 503), count: 5);
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => RetryWire(origin, attempts: 2, delay: fast)).fetch();
      expect(result.valueOrNull?.status, 503);
      expect(container.queries, 2);
    });

    test('does not send again after a client error', () async {
      container.next(MkAnswer(status: 404), count: 5);
      final result = await Request(
        uri: await start(),
        wire: const HttpWire(),
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(script.calls, 1);
    });

    test('does not send again after a cancellation', () async {
      final script = _ScriptWire([const Err(CancelledFailure())]);
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        wire: script,
      ).through((origin) => RetryWire(origin, delay: fast)).fetch();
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
        ..next(MkAnswer(status: 302, headers: Headers.of({'Location': ['/a', 'https://other.test/b']})))
        ..next(MkAnswer.text(200, 'followed'));
      final result = await Request(uri: base, wire: mock).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(result.valueOrNull?.headers.values('location'), ['/a', 'https://other.test/b']);
      expect(mock.queries, 1);
    });
  });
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
