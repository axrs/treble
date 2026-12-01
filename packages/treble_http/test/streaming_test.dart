import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

void main() {
  late HttpServer server;
  late Completer<void> release;
  late SharedClient shared;
  late Api api;
  const big = 5 * 1024 * 1024;

  setUp(() async {
    release = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final response = request.response..bufferOutput = false;
      try {
        switch (request.uri.path) {
          case '/chunks':
            response.write('first');
            await response.flush();
            await release.future;
            response.write('second');
          case '/big':
            response.contentLength = big;
            final chunk = List<int>.filled(64 * 1024, 7);
            for (var sent = 0; sent < big; sent += chunk.length) {
              response.add(chunk);
              await response.flush();
            }
          default:
            response.write('ok');
        }
        await response.close();
      } on Object {
        // The client stopped the transfer.
      }
    });
    shared = SharedClient(create: () => pooledClient(maxConnectionsPerHost: 1));
    api = Api(
      base: Uri.parse('http://127.0.0.1:${server.port}'),
      wire: HttpWire(client: shared.client),
    );
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    await shared.close();
    await server.close(force: true);
  });

  Future<void> expectStillWorks() async {
    expect((await api.get('ok')).valueOrNull?.text.valueOrNull, 'ok');
  }

  test('gives the first chunk before the server sends the rest', () async {
    final reply = (await api.stream('chunks')).valueOrNull!;
    final chunks = StreamIterator(reply.body.map(utf8.decode));
    expect(await chunks.moveNext(), isTrue);
    expect(chunks.current, 'first');
    expect(release.isCompleted, isFalse);
    release.complete();
    final rest = StringBuffer();
    while (await chunks.moveNext()) {
      rest.write(chunks.current);
    }
    expect(rest.toString(), 'second');
  });

  test('a cancel during the body gives a CancelledFailure and keeps the client', () async {
    final token = CancelToken();
    final reply = (await api.stream('chunks', cancelToken: token)).valueOrNull!;
    Timer(const Duration(milliseconds: 100), token.cancel);
    expect((await reply.read()).failureOrNull, isA<CancelledFailure>());
    await expectStillWorks();
  });

  test('the read timeout stops a slow body', () async {
    final reply = (await api.stream(
      'chunks',
      timeouts: const Timeouts(request: Duration(milliseconds: 100)),
    )).valueOrNull!;
    expect((await reply.read()).failureOrNull, isA<TimeoutFailure>());
    await expectStillWorks();
  });

  test('discard stops the transfer and releases the connection', () async {
    final reply = (await api.stream('big')).valueOrNull!;
    expect(reply.length, big);
    await reply.discard();
    await expectStillWorks();
  });

  test('saves a large body to a file in chunks', () async {
    final temp = await Directory.systemTemp.createTemp('treble-http');
    final file = File('${temp.path}/big.bin');
    var chunks = 0;
    final saved = await api.stream('big').flatMap((reply) async {
      final counted = StreamedResponse(
        status: reply.status,
        headers: reply.headers,
        body: reply.body.map((chunk) {
          chunks++;
          return chunk;
        }),
      );
      return counted.saveTo(file);
    });
    expect(saved.valueOrNull, big);
    expect(await file.length(), big);
    expect(chunks, greaterThan(1));
    await temp.delete(recursive: true);
  });

  test('a default wire closes its own client after the body', () async {
    final own = Api(base: api.base, wire: const HttpWire());
    final reply = (await own.stream('ok')).valueOrNull!;
    expect((await reply.read()).valueOrNull?.text.valueOrNull, 'ok');
  });

  test('works through RetryWire and assertSuccess', () async {
    final text = await api
        .through(RetryWire.decorator())
        .stream('ok')
        .flatMap((reply) => reply.assertSuccess())
        .flatMap((reply) => reply.read())
        .andThen((response) => response.text);
    expect(text.valueOrNull, 'ok');
  });
}
