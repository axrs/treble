import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' as dio;
import 'package:test/test.dart';
import 'package:treble_dio/treble_dio.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

/// Checks that both transports apply the limits of `Timeouts` in the same way.
void main() {
  late HttpServer server;
  late Uri base;
  late Completer<void> release;
  late dio.Dio client;
  late Map<String, int> hits;

  setUp(() async {
    hits = {};
    release = Completer<void>();
    client = dio.Dio();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      final response = request.response;
      hits.update(request.uri.path, (n) => n + 1, ifAbsent: () => 1);
      try {
        switch (request.uri.path) {
          case '/silent':
            await release.future;
          case '/stall':
            response.bufferOutput = false;
            response.write('part');
            await response.flush();
            await release.future;
          case '/drip':
            response.bufferOutput = false;
            for (var i = 0; i < 8; i++) {
              response.write('$i');
              await response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          case '/upload':
            final length = await request.fold<int>(0, (sum, part) => sum + part.length);
            response.write('$length');
          case '/sum':
            var length = 0;
            var sum = 0;
            await for (final part in request) {
              length += part.length;
              for (final byte in part) {
                sum += byte;
              }
            }
            response.write('$length $sum');
          default:
            response.write('ok');
        }
        await response.close();
      } on Object {
        // The client stopped the request.
      }
    });
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    client.close(force: true);
    await server.close(force: true);
  });

  const short = Duration(milliseconds: 150);
  const enough = Duration(milliseconds: 300);

  for (final (name, wire) in <(String, Wire Function())>[
    ('HttpWire', () => const HttpWire()),
    ('DioWire', () => DioWire(client: client)),
  ]) {
    Request request(String path, Timeouts timeouts, {HttpMethod method = HttpMethod.get, RequestBody? body}) => Request(
      uri: base.appendPath(path),
      method: method,
      body: body ?? const EmptyBody(),
      timeouts: timeouts,
      wire: wire(),
    );

    Future<HttpFailure?> failureIn(
      Future<Result<Response>> pending, {
      Duration within = const Duration(seconds: 3),
    }) async {
      final watch = Stopwatch()..start();
      final failure = (await pending).failureOrNull;
      expect(watch.elapsed, lessThan(within));
      return failure;
    }

    group('$name socket limit', () {
      test('stops a server that sends no headers', () async {
        final failure = await failureIn(request('silent', const Timeouts(socket: short)).fetch());
        expect(failure, isA<TimeoutFailure>());
      });

      test('stops a body that stops', () async {
        final failure = await failureIn(request('stall', const Timeouts(socket: short)).fetch());
        expect(failure, isA<TimeoutFailure>());
        expect(failure?.message, 'The connection had no data for too long.');
      });

      test('does not stop a body that is slow and continues', () async {
        final result = await request('drip', const Timeouts(socket: enough)).fetch();
        expect(result.valueOrNull?.text.valueOrNull, '01234567');
      });

      test('the request limit stops the same slow body', () async {
        final failure = await failureIn(request('drip', const Timeouts(request: short)).fetch());
        expect(failure, isA<TimeoutFailure>());
        expect(failure?.message, 'The request time was too long.');
      });

      test('does not apply before the code reads the body', () async {
        final reply = (await request('ok', const Timeouts(socket: short)).stream()).valueOrNull!;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect((await reply.read()).valueOrNull?.text.valueOrNull, 'ok');
      });

      test('does not apply while the code pauses the body', () async {
        final reply = (await request('drip', const Timeouts(socket: enough)).stream()).valueOrNull!;
        final bytes = <int>[];
        final done = Completer<void>();
        late StreamSubscription<List<int>> subscription;
        subscription = reply.body.listen(
          (part) {
            if (bytes.isEmpty) {
              subscription.pause();
              Timer(const Duration(milliseconds: 600), subscription.resume);
            }
            bytes.addAll(part);
          },
          onError: done.completeError,
          onDone: done.complete,
        );
        await done.future;
        await subscription.cancel();
        expect(utf8.decode(bytes), '01234567');
      });

      test('does not stop an upload that is slow and continues', () async {
        final parts = Stream<List<int>>.periodic(
          const Duration(milliseconds: 50),
          (_) => List.filled(1000, 1),
        ).take(8);
        final result = await request(
          'upload',
          const Timeouts(socket: enough),
          method: HttpMethod.post,
          body: StreamBody(parts, length: 8000),
        ).fetch();
        expect(result.valueOrNull?.text.valueOrNull, '8000');
      });

      test('stops an upload that stops', () async {
        final parts = StreamController<List<int>>()..add(List.filled(1000, 1));
        addTearDown(() => unawaited(parts.close()));
        final failure = await failureIn(
          request(
            'upload',
            const Timeouts(socket: short),
            method: HttpMethod.post,
            body: StreamBody(parts.stream, length: 2000),
          ).fetch(),
        );
        expect(failure, isA<TimeoutFailure>());
      });

      test('a large byte body is not one long silence', () async {
        // The client sends the bytes in parts, so each part starts the time again.
        final result = await request(
          'upload',
          const Timeouts(socket: Duration(seconds: 2)),
          method: HttpMethod.post,
          body: BytesBody(List.filled(4 * 1024 * 1024, 7)),
        ).fetch();
        expect(result.valueOrNull?.text.valueOrNull, '${4 * 1024 * 1024}');
      });

      test('sends a custom body of a List<int> whole', () async {
        final bytes = List<int>.generate(200000, (i) => i % 251);
        final result = await request(
          'sum',
          const Timeouts(socket: Duration(seconds: 2)),
          method: HttpMethod.post,
          body: _ListBody(bytes),
        ).fetch();
        expect(result.valueOrNull?.text.valueOrNull, '${bytes.length} ${bytes.reduce((a, b) => a + b)}');
      });
    });

    group('$name limits', () {
      test('a limit of zero or less gives an InvalidRequestFailure and sends nothing', () async {
        for (final timeouts in const [
          Timeouts(connect: Duration.zero),
          Timeouts(connect: Duration(seconds: -1)),
          Timeouts(socket: Duration.zero),
          Timeouts(request: Duration(seconds: -1)),
        ]) {
          final result = await request('ok', timeouts).through(RetryWire.decorator()).fetch();
          expect(result.failureOrNull, isA<InvalidRequestFailure>());
        }
        expect(hits, isEmpty);
      });

      test('the request limit applies to each attempt, and OneMinuteWire to all attempts', () async {
        const delay = Duration(milliseconds: 50);
        final each = Stopwatch()..start();
        final retried = await request(
          'silent',
          const Timeouts(request: short),
        ).through(RetryWire.decorator(delay: delay)).fetch();
        expect(retried.failureOrNull, isA<TimeoutFailure>());
        expect(each.elapsed, greaterThanOrEqualTo(short * 3));
        expect(hits['/silent'], 3);

        final all = Stopwatch()..start();
        final limited = await request('silent', const Timeouts(request: short))
            .through(RetryWire.decorator(delay: delay))
            .through(OneMinuteWire.decorator(limit: const Duration(milliseconds: 250)))
            .fetch();
        expect(limited.failureOrNull, isA<TimeoutFailure>());
        expect(all.elapsed, lessThan(short * 3));
      });
    });
  }
}

/// A body of a caller that gives a list that is not a `Uint8List`.
final class _ListBody extends RequestBody {
  const _ListBody(this.bytes);

  final List<int> bytes;

  @override
  Result<EncodedBody> encode() => Ok(EncodedBody.bytes(bytes));
}
