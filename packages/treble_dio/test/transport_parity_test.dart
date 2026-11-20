import 'dart:io';

import 'package:dio/dio.dart' as dio;
import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_dio/treble_dio.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

/// Checks that both transports give the same stream details.
void main() {
  late HttpServer server;
  late Uri base;
  late dio.Dio client;

  setUp(() async {
    client = dio.Dio();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/gzip':
          final data = gzip.encode(List.filled(10000, 65));
          response.headers.set('content-encoding', 'gzip');
          response.contentLength = data.length;
          response.add(data);
        case '/empty':
          response.statusCode = 204;
        case '/lines':
          // Send one header on two lines, and two cookies, as raw bytes.
          final socket = await response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\nCache-Control: no-cache\r\nCache-Control: no-store\r\n'
            'Set-Cookie: a=1; Expires=Wed, 21 Oct 2015 07:28:00 GMT\r\nSet-Cookie: b=2\r\n'
            'Content-Length: 0\r\nConnection: close\r\n\r\n',
          );
          await socket.close();
          return;
        default:
          response.contentLength = 100;
          if (request.method != 'HEAD') response.add(List.filled(100, 1));
      }
      await response.close();
    });
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  for (final (name, wire) in <(String, Wire Function())>[
    ('HttpWire', () => const HttpWire()),
    ('DioWire', () => DioWire(client: client)),
  ]) {
    Future<StreamedResponse> stream(String path, {HttpMethod method = HttpMethod.get}) async =>
        (await Request(uri: base.appendPath(path), method: method, wire: wire()).stream()).valueOrNull!;

    group(name, () {
      test('a header on two lines gives one value, and each cookie stays apart', () async {
        final headers = (await stream('lines')).headers;
        // IOClient of package:http joins the lines with a comma and no space.
        expect(headers.values('cache-control').single, matches(RegExp(r'^no-cache, ?no-store$')));
        expect(headers.first('cache-control'), contains('no-store'));
        expect(headers.values('set-cookie'), ['a=1; Expires=Wed, 21 Oct 2015 07:28:00 GMT', 'b=2']);
      });

      test('length is the number of bytes of a plain body', () async {
        final reply = await stream('plain');
        expect(reply.length, 100);
        expect((await reply.read()).valueOrNull?.bytes, hasLength(100));
      });

      test('length is 0 for a HEAD reply', () async {
        final reply = await stream('plain', method: HttpMethod.head);
        expect(reply.length, 0);
        expect((await reply.read()).valueOrNull?.bytes, isEmpty);
      });

      test('length is 0 for a 204 reply', () async {
        final reply = await stream('empty');
        expect(reply.length, 0);
        expect((await reply.read()).valueOrNull?.bytes, isEmpty);
      });

      test('length is null for a decoded gzip body', () async {
        final reply = await stream('gzip');
        expect(reply.length, isNull);
        expect((await reply.read()).valueOrNull?.bytes, hasLength(10000));
      });

      test('a second read gives a clear failure', () async {
        final reply = await stream('plain');
        await reply.read();
        final again = await reply.read();
        expect(again.failureOrNull, isA<InvalidRequestFailure>());
        expect(again.failureOrNull?.message, contains('read before'));
      });
    });
  }

  group('requests', () {
    late MkServerContainer container;
    late Uri home;

    setUp(() async {
      container = MkServerContainer()..next(MkAnswer(), count: 10);
      home = (await container.start()).valueOrNull!;
    });

    tearDown(() => container.stop());

    for (final (name, wire) in <(String, Wire Function())>[
      ('HttpWire', () => const HttpWire()),
      ('DioWire', () => DioWire(client: client)),
    ]) {
      test('$name: a request Content-Type replaces the body type', () async {
        await Request(
          uri: home,
          method: HttpMethod.post,
          body: JsonBody({'a': 1}),
          headers: Headers.of({'Content-Type': 'application/vnd.test+json'}),
          wire: wire(),
        ).fetch();
        expect(container.take().valueOrNull, hasHeader('content-type', ['application/vnd.test+json']));
      });

      test('$name: a request that is not valid gives a failure that is not retryable', () async {
        final requests = [
          Request(uri: home, headers: Headers.of({'X-Bad': 'a\r\nInjected: yes'}), wire: wire()),
          Request(uri: home, headers: Headers.of({'Bad Name': 'x'}), wire: wire()),
          Request(uri: home, headers: Headers.of({'X-Name': 'café'}), wire: wire()),
          Request(uri: home, method: const HttpMethod('GE T'), wire: wire()),
          Request(uri: Uri.parse('ftp://127.0.0.1/x'), wire: wire()),
        ];
        for (final request in requests) {
          final failure = (await request.fetch()).failureOrNull;
          expect(failure, isA<InvalidRequestFailure>());
          expect(failure?.retryable, isFalse);
        }
        expect(container.queries, 0);
      });
    }
  });
}
