import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

void main() {
  late HttpServer server;
  late Uri base;
  late Completer<void> release;
  var busy = 0;

  setUp(() async {
    release = Completer<void>();
    busy = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      final response = request.response;
      try {
        switch (request.uri.path) {
          case '/busy-once':
            busy++;
            response.statusCode = busy == 1 ? 503 : 200;
            response.write('attempt $busy');
          case '/slow':
            await release.future;
          default:
            response.write('ok');
        }
        await response.close();
      } on Object {
        // The client aborted the request.
      }
    });
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
  });

  Request request(String path, HttpWire wire, {CancelToken? token}) =>
      Request(uri: base.appendPath(path), wire: wire, cancelToken: token);

  group('AbortableClient', () {
    test('the default client sends a request', () async {
      final client = AbortableClient();
      final result = await request('ok', HttpWire(client: client)).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'ok');
      client.close();
    });

    test('retry sends again after a status of 503', () async {
      final client = AbortableClient.retry(AbortableClient(), delay: (_) => Duration.zero);
      final result = await request('busy-once', HttpWire(client: client)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(result.valueOrNull?.text.valueOrNull, 'attempt 2');
      client.close();
    });

    test('retry uses the rule that the caller gives', () async {
      final client = AbortableClient.retry(AbortableClient(), when: (_) => false);
      final result = await request('busy-once', HttpWire(client: client)).fetch();
      expect(result.valueOrNull?.status, 503);
      client.close();
    });

    for (final (name, create) in <(String, AbortableClient Function())>[
      ('the default client', AbortableClient.new),
      ('a retry client', () => AbortableClient.retry(AbortableClient())),
      ('a pooled client', pooledClient),
      ('an IO client', () => abortableIoClient(HttpClient())),
    ]) {
      test('$name stops the request after a cancel', () async {
        final client = create();
        final token = CancelToken();
        final watch = Stopwatch()..start();
        final pending = request('slow', HttpWire(client: client), token: token).fetch();
        Timer(const Duration(milliseconds: 100), token.cancel);
        expect((await pending).failureOrNull, isA<CancelledFailure>());
        expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
        final next = await request('ok', HttpWire(client: client)).fetch();
        expect(next.valueOrNull?.text.valueOrNull, 'ok');
        client.close();
      });
    }
  });

  group('HttpWire', () {
    test('a wire with an AbortableClient is abortable', () {
      expect(const HttpWire().abortable, isTrue);
      expect(HttpWire(client: AbortableClient()).abortable, isTrue);
    });

    test('an unchecked wire uses any client and is not abortable', () async {
      final wire = HttpWire.unchecked(client: MockClient((_) async => http.Response('mock', 200)));
      expect(wire.abortable, isFalse);
      final result = await request('ok', wire).fetch();
      expect(result.valueOrNull?.text.valueOrNull, 'mock');
    });
  });
}
