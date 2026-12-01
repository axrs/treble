import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' as dio;
import 'package:dio/io.dart';
import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_dio/treble_dio.dart';

void main() {
  group('DioWire with the mock server', () {
    late MkServerContainer container;
    late dio.Dio client;

    setUp(() {
      container = MkServerContainer();
      client = dio.Dio();
    });

    tearDown(() async {
      client.close(force: true);
      await container.stop();
    });

    Future<Result<Response>> send(
      RequestBody body, {
      MkAnswer? answer,
      Headers headers = const Headers.empty(),
    }) async {
      container.next(answer ?? MkAnswer());
      final home = (await container.start()).valueOrNull!;
      return Request(
        uri: home.appendPath('items'),
        method: HttpMethod.post,
        headers: headers,
        body: body,
        wire: DioWire(client: client),
      ).fetch();
    }

    MkQuery seen() => container.take().valueOrNull!;

    test('maps the reply to a response', () async {
      final response = (await send(
        const EmptyBody(),
        answer: MkAnswer.text(201, 'ok').copyWith(reason: 'Created', headers: Headers.of({'X-Kind': 'test'})),
      )).valueOrNull!;
      expect(response.status, 201);
      expect(response.reason, 'Created');
      expect(response.text.valueOrNull, 'ok');
      expect(response.headers.first('x-kind'), 'test');
      final query = seen();
      expect(query.method, HttpMethod.post);
      expect(query.uri.path, '/items');
      expect(query.body, isEmpty);
    });

    test('gives a client error as an Ok', () async {
      final result = await send(const EmptyBody(), answer: MkAnswer.text(409, 'taken'));
      expect(result.valueOrNull?.status, 409);
      expect(result.valueOrNull?.text.valueOrNull, 'taken');
    });

    test('sends text as UTF-8', () async {
      await send(const TextBody('hé'));
      final query = seen();
      expect(query.body, utf8.encode('hé'));
      expect(query.headers.first('content-type'), startsWith('text/plain'));
    });

    test('sends bytes and joins header values', () async {
      await send(
        BytesBody([1, 2, 3]),
        headers: Headers.of({
          'Accept': ['a', 'b'],
          'Cookie': ['x=1', 'y=2'],
          'Content-Type': 'application/x-test',
        }),
      );
      final query = seen();
      expect(query.body, [1, 2, 3]);
      expect(query.headers.first('accept'), 'a, b');
      expect(query.headers.first('cookie'), 'x=1; y=2');
      expect(query.headers.first('content-type'), 'application/x-test');
    });

    test('sends JSON', () async {
      await send(
        JsonBody({
          'a': [1, 2],
        }),
      );
      final query = seen();
      expect(jsonDecode(query.text.valueOrNull!), {
        'a': [1, 2],
      });
      expect(query.headers.first('content-type'), startsWith('application/json'));
    });

    test('sends form fields', () async {
      await send(FormBody().param('a', 'x y').param('a', '&'));
      final query = seen();
      expect(query.text.valueOrNull, 'a=x+y&a=%26');
      expect(query.headers.first('content-type'), startsWith('application/x-www-form-urlencoded'));
    });

    test('sends a stream with its length', () async {
      await send(
        StreamBody(
          Stream.fromIterable([
            [1],
            [2, 3],
          ]),
          length: 3,
        ),
      );
      final query = seen();
      expect(query.body, [1, 2, 3]);
      expect(query.headers.first('content-length'), '3');
    });

    test('sends multipart parts with a boundary', () async {
      await send(MultipartBody([const FieldPart('name', 'Jeff')]));
      final query = seen();
      expect(query.headers.first('content-type'), startsWith('multipart/form-data; boundary='));
      expect(query.text.valueOrNull, contains('Jeff'));
    });

    test('sends the boundary of a multipart body, not the type of the request', () async {
      await send(
        MultipartBody([const FieldPart('a', 'b')]),
        headers: Headers.of({'Content-Type': 'application/json'}),
      );
      final query = seen();
      final type = query.headers.values('content-type');
      expect(type, [startsWith('multipart/form-data; boundary=')]);
      expect(query.text.valueOrNull, contains('--${type.single.split('boundary=').last}\r\n'));
    });

    test('sends the type of a form body, not a different type of the request', () async {
      await send(
        FormBody().param('a', 'b'),
        headers: Headers.of({'Content-Type': 'application/json'}),
      );
      expect(seen().headers.values('content-type'), ['application/x-www-form-urlencoded; charset=utf-8']);
    });

    test('keeps a form type of the request', () async {
      await send(
        FormBody().param('a', 'b'),
        headers: Headers.of({'Content-Type': 'application/x-www-form-urlencoded'}),
      );
      expect(seen().headers.values('content-type'), ['application/x-www-form-urlencoded']);
    });

    test('works with the Treble wires and views', () async {
      container.next(MkAnswer.text(200, '{"id": 7}'));
      final home = (await container.start()).valueOrNull!;
      final id =
          await Request(
                uri: home,
                wire: DioWire(client: client),
              )
              .through(UserAgentWire.decorator(agent: 'Test/1'))
              .fetch()
              .andThen((r) => r.rest.assertStatus(200))
              .andThen(
                (r) => r.json.decode(
                  (json) => switch (json) {
                    {'id': final int id} => Ok(id),
                    _ => const Err<int>(DecodeFailure('no id')),
                  },
                ),
              );
      expect(id.valueOrNull, 7);
      expect(seen().headers.first('user-agent'), 'Test/1');
    });

    test('uses the interceptors of the client', () async {
      client.interceptors.add(
        dio.InterceptorsWrapper(
          onRequest: (options, handler) {
            options.headers['x-intercepted'] = 'yes';
            handler.next(options);
          },
        ),
      );
      await send(const EmptyBody());
      expect(seen().headers.first('x-intercepted'), 'yes');
    });

    test('gives the connect limit to Dio and keeps the receive limit of the client', () async {
      final seen = <dio.RequestOptions>[];
      client
        ..options.receiveTimeout = const Duration(seconds: 9)
        ..interceptors.add(
          dio.InterceptorsWrapper(
            onRequest: (options, handler) {
              seen.add(options);
              handler.next(options);
            },
          ),
        );
      container.next(MkAnswer.text(200, 'ok'));
      final home = (await container.start()).valueOrNull!;
      await Request(
        uri: home,
        timeouts: const Timeouts(connect: Duration(seconds: 3), socket: Duration(seconds: 4)),
        wire: DioWire(client: client),
      ).fetch();
      expect(seen.single.connectTimeout, const Duration(seconds: 3));
      expect(seen.single.receiveTimeout, const Duration(seconds: 9));
    });

    test('the default wire creates and closes its own client', () async {
      container.next(MkAnswer.text(200, 'own'));
      final home = (await container.start()).valueOrNull!;
      final result = await Request(uri: home, wire: const DioWire()).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'own');
    });
  });

  group('DioWire with a shared client and a redirect', () {
    late MkServerContainer first;
    late MkServerContainer other;
    late dio.Dio client;
    late int intercepted;

    setUp(() {
      first = MkServerContainer();
      other = MkServerContainer();
      intercepted = 0;
      client =
          dio.Dio(
              dio.BaseOptions(headers: {'Authorization': 'Bearer base'}, queryParameters: {'api_key': 'base'}),
            )
            ..interceptors.add(
              dio.InterceptorsWrapper(
                onRequest: (options, handler) {
                  intercepted++;
                  options.headers['X-Api-Key'] = 'intercepted';
                  handler.next(options);
                },
              ),
            );
    });

    tearDown(() async {
      client.close(force: true);
      await first.stop();
      await other.stop();
    });

    Future<(MkQuery, MkQuery)> follow(Uri Function(Uri firstHome, Uri otherHome) target) async {
      final otherHome = (await other.start()).valueOrNull!;
      final firstHome = (await first.start()).valueOrNull!;
      first.next(MkAnswer(status: 302, headers: Headers.of({'Location': '${target(firstHome, otherHome)}'})));
      first.next(MkAnswer.text(200, 'same'));
      other.next(MkAnswer.text(200, 'other'));
      final result = await Request(
        uri: firstHome.resolve('start'),
        wire: DioWire(client: client),
      ).through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 200);
      final start = first.take().valueOrNull!;
      final next = first.take().valueOrNull ?? other.take().valueOrNull!;
      return (start, next);
    }

    test('does not send the credentials of the client to a different origin', () async {
      final (start, next) = await follow((_, otherHome) => otherHome.resolve('steal'));
      expect(start.headers.values('authorization'), ['Bearer base']);
      expect(start.headers.values('x-api-key'), ['intercepted']);
      expect(start.uri.queryParameters['api_key'], 'base');
      expect(next.uri.path, '/steal');
      expect(next.headers.values('authorization'), isEmpty);
      expect(next.headers.values('x-api-key'), isEmpty);
      expect(next.uri.queryParameters, isNot(contains('api_key')));
      expect(intercepted, 1);
    });

    test('keeps the credentials of the client for a redirect to the same origin', () async {
      final (_, next) = await follow((firstHome, _) => firstHome.resolve('moved'));
      expect(next.uri.path, '/moved');
      expect(next.headers.values('authorization'), ['Bearer base']);
      expect(next.headers.values('x-api-key'), ['intercepted']);
      expect(intercepted, 2);
    });

    test('does not close the shared client after a redirect to a different origin', () async {
      await follow((_, otherHome) => otherHome.resolve('steal'));
      // The answer 'same' of the setup is still in the queue.
      final again = await Request(
        uri: first.home.resolve('again'),
        wire: DioWire(client: client),
      ).fetch();
      expect(again.valueOrNull?.text.valueOrNull, 'same');
    });
  });

  group('DioWire failures', () {
    test('gives an InvalidRequestFailure for a URI that is not absolute', () async {
      final result = await Request(uri: Uri.parse('/relative'), wire: const DioWire()).fetch();
      expect(result.failureOrNull, isA<InvalidRequestFailure>());
    });

    test('gives the failure of the body', () async {
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        body: const _BadBody(),
        wire: const DioWire(),
      ).fetch();
      expect(result.failureOrNull?.message, 'bad');
    });

    test('a cancelled token prevents the dispatch', () async {
      final token = CancelToken()..cancel();
      final result = await Request(
        uri: Uri.parse('http://localhost/'),
        cancelToken: token,
        wire: const DioWire(),
      ).fetch();
      expect(result.failureOrNull, isA<CancelledFailure>());
    });

    test('a refused connection gives a ConnectionFailure', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final result = await Request(uri: Uri.parse('http://127.0.0.1:$port/'), wire: const DioWire()).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(result.failureOrNull?.retryable, isTrue);
    });
  });

  group('DioWire with PinnedWire', () {
    late HttpServer secure;
    late Uri home;
    late int served;
    List<int> fixture(String name) => File('../../test/fixtures/$name').readAsBytesSync();

    setUp(() async {
      served = 0;
      final context = SecurityContext()
        ..useCertificateChain('../../test/fixtures/cert.pem')
        ..usePrivateKey('../../test/fixtures/key.pem');
      secure = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
      secure.listen((request) {
        served++;
        request.response.write('secret');
        unawaited(request.response.close());
      });
      home = Uri.parse('https://127.0.0.1:${secure.port}/');
    });

    tearDown(() => secure.close(force: true));

    test('accepts a server with a pinned certificate', () async {
      final result = await Request(
        uri: home,
        wire: const DioWire(),
      ).through(PinnedWire.decorator(certificates: [fixture('cert.pem')])).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'secret');
    });

    test('refuses a server whose certificate is not pinned', () async {
      final result = await Request(
        uri: home,
        wire: const DioWire(),
      ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(served, 0);
    });

    test('a wire that follows redirects by itself sends nothing inside it', () async {
      for (final decorator in <WireDecorator>[
        PinnedWire.decorator(certificates: [fixture('cert.pem')]),
        HttpsOnlyWire.decorator(),
      ]) {
        final result = await Request(
          uri: home,
          wire: const DioWire(followRedirects: true),
        ).through(decorator).fetch();
        expect(result.failureOrNull, isA<InvalidRequestFailure>());
      }
      expect(served, 0);
    });

    test('refuses an adapter with a SecurityContext of its own, and sends nothing', () async {
      final client = dio.Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => HttpClient(context: SecurityContext())..badCertificateCallback = (_, _, _) => true,
        );
      addTearDown(() => client.close(force: true));
      final result = await Request(
        uri: home,
        wire: DioWire(client: client),
      ).through(PinnedWire.decorator(certificates: [fixture('other_cert.pem')])).fetch();
      expect(result.failureOrNull, isA<InvalidRequestFailure>());
      expect(served, 0);
    });

    test('a shared client with PinnedWire.httpClient keeps the pins under an HttpOverrides.global', () async {
      HttpOverrides.global = _AcceptAll();
      addTearDown(() => HttpOverrides.global = null);
      Future<Result<Response>> fetch(String pin) async {
        final pinned = PinnedWire.httpClient(certificates: [fixture(pin)]).valueOrNull!;
        final client = dio.Dio()..httpClientAdapter = IOHttpClientAdapter(createHttpClient: () => pinned);
        try {
          return await Request(
            uri: home,
            wire: DioWire(client: client),
          ).fetch();
        } finally {
          client.close(force: true);
        }
      }

      final refused = await fetch('other_cert.pem');
      expect(refused.failureOrNull, isA<ConnectionFailure>());
      expect(served, 0);
      final accepted = await fetch('cert.pem');
      expect(accepted.valueOrNull?.text.valueOrNull, 'secret');
    });
  });

  group('DioWire with a slow server', () {
    late HttpServer server;
    late Uri base;
    late Completer<void> release;
    late dio.Dio client;

    setUp(() async {
      release = Completer<void>();
      client = dio.Dio();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = Uri.parse('http://127.0.0.1:${server.port}');
      server.listen((request) async {
        final response = request.response;
        try {
          switch (request.uri.path) {
            case '/slow-headers':
              await release.future;
            case '/slow-body':
              response.bufferOutput = false;
              response.write('part');
              await response.flush();
              await release.future;
            case '/redirect':
              response
                ..statusCode = 302
                ..headers.set('Location', '/ok');
            case '/two-locations':
              // HttpServer joins the values of one header, so write the lines as raw bytes.
              final socket = await response.detachSocket(writeHeaders: false);
              socket.write(
                'HTTP/1.1 302 Found\r\nLocation: /ok\r\nLocation: https://other.test/x\r\n'
                'Content-Length: 0\r\nConnection: close\r\n\r\n',
              );
              await socket.close();
              return;
            default:
              response.headers.add('Set-Cookie', 'a=1');
              response.headers.add('Set-Cookie', 'b=2');
              response.write('ok');
          }
          await response.close();
        } on Object {
          // The client cancelled the request.
        }
      });
    });

    tearDown(() async {
      if (!release.isCompleted) release.complete();
      client.close(force: true);
      await server.close(force: true);
    });

    Request request(String path, {CancelToken? token, Duration? read, DioWire? wire}) => Request(
      uri: base.appendPath(path),
      wire: wire ?? DioWire(client: client),
      cancelToken: token,
      timeouts: Timeouts(request: read),
    );

    test('keeps each Set-Cookie value', () async {
      final response = (await request('ok').fetch()).valueOrNull!;
      expect(response.headers.values('set-cookie'), ['a=1', 'b=2']);
    });

    test('keeps each Location value, so that AutoRedirectingWire does not follow two', () async {
      final result = await request('two-locations').through(AutoRedirectingWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 302);
      expect(result.valueOrNull?.headers.values('location'), ['/ok', 'https://other.test/x']);
    });

    test('follows a redirect only if followRedirects is true', () async {
      expect(
        (await request(
          'redirect',
          wire: DioWire(client: client, followRedirects: true),
        ).fetch()).valueOrNull?.text.valueOrNull,
        'ok',
      );
      final kept = await request('redirect', wire: DioWire(client: client)).fetch();
      expect(kept.valueOrNull?.status, 302);
    });

    for (final path in ['slow-headers', 'slow-body']) {
      test('cancels in flight on $path and keeps the client', () async {
        final token = CancelToken();
        final watch = Stopwatch()..start();
        final pending = request(path, token: token).fetch();
        Timer(const Duration(milliseconds: 150), token.cancel);
        expect((await pending).failureOrNull, isA<CancelledFailure>());
        expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
        expect((await request('ok').fetch()).valueOrNull?.text.valueOrNull, 'ok');
      });

      test('the read timeout stops $path', () async {
        final result = await request(path, read: const Duration(milliseconds: 150)).fetch();
        expect(result.failureOrNull, isA<TimeoutFailure>());
        expect((await request('ok').fetch()).valueOrNull?.text.valueOrNull, 'ok');
      });
    }

    test('a cancel after completion does not change the result', () async {
      final token = CancelToken();
      final result = await request('ok', token: token, read: const Duration(seconds: 5)).fetch();
      token.cancel();
      expect(result.valueOrNull?.status, 200);
    });
  });
}

final class _BadBody extends RequestBody {
  const _BadBody();

  @override
  Result<EncodedBody> encode() => const Err(InvalidRequestFailure('bad'));
}

/// Overrides that make each `HttpClient` accept each certificate.
final class _AcceptAll extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..badCertificateCallback = (_, _, _) => true;
}
