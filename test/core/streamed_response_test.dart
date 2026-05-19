import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

/// A transport that streams [chunks] with a [gap] between them.
///
/// It obeys the cancel token of the request.
final class _ChunkWire implements StreamWire {
  _ChunkWire(this.chunks, {this.gap = Duration.zero});

  final List<String> chunks;
  final Duration gap;
  var calls = 0;
  var cancelled = 0;

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    calls++;
    final token = request.cancelToken;
    final out = StreamController<List<int>>();
    var stopped = false;
    out.onCancel = () {
      stopped = true;
      cancelled++;
    };
    unawaited(
      token?.whenCancelled.then((_) {
        if (stopped) return;
        stopped = true;
        out.addError(const CancelledFailure());
        unawaited(out.close());
      }),
    );
    unawaited(() async {
      for (final chunk in chunks) {
        await Future<void>.delayed(gap);
        if (stopped) return;
        out.add(utf8.encode(chunk));
      }
      if (!stopped) {
        stopped = true;
        await out.close();
      }
    }());
    return Ok(StreamedResponse(status: 200, reason: 'OK', body: out.stream));
  }
}

void main() {
  final base = Uri.parse('https://api.test');

  group('StreamedResponse', () {
    test('of streams the body of a response', () async {
      final reply = StreamedResponse.of(DefaultResponse.text(status: 201, body: 'hi', reason: 'Created'));
      expect([reply.status, reply.reason, reply.length], [201, 'Created', 2]);
      expect((await reply.read()).valueOrNull?.text.valueOrNull, 'hi');
    });

    test('read and pipe give the failure of the transfer', () async {
      Stream<List<int>> failing() async* {
        yield [1];
        throw const ConnectionFailure('lost');
      }

      final read = await StreamedResponse(status: 200, body: failing()).read();
      expect(read.failureOrNull?.message, 'lost');
      final sink = _ListSink();
      final piped = await StreamedResponse(status: 200, body: failing()).pipe(sink);
      expect(piped.failureOrNull?.message, 'lost');
      expect(sink.closed, isTrue);
    });

    test('pipe gives the failure of the transfer to a sink that keeps the error', () async {
      final body = StreamController<List<int>>();
      final sink = StreamController<List<int>>();
      final errors = <Object>[];
      sink.stream.listen((_) {}, onError: errors.add);
      scheduleMicrotask(() async {
        body
          ..add([1, 2, 3])
          ..addError(const ConnectionFailure('reset'));
        await body.close();
      });
      final piped = await StreamedResponse(status: 200, body: body.stream).pipe(sink);
      expect(piped.failureOrNull?.message, 'reset');
      // The sink also receives the error, as before.
      expect(errors.single, isA<ConnectionFailure>());
    });

    test('pipe gives a different error of the body as a ConnectionFailure', () async {
      final sink = StreamController<List<int>>();
      sink.stream.listen((_) {}, onError: (Object _) {});
      final reply = StreamedResponse(status: 200, body: Stream<List<int>>.error(const FormatException('x')));
      expect((await reply.pipe(sink)).failureOrNull, isA<ConnectionFailure>());
      final file = StreamedResponse(status: 200, body: Stream<List<int>>.error(const FormatException('x')));
      expect((await file.pipe(_ListSink())).failureOrNull, isA<ConnectionFailure>());
    });

    test('a different error becomes a ConnectionFailure', () async {
      final reply = StreamedResponse(status: 200, body: Stream<List<int>>.error(StateError('x')));
      expect((await reply.read()).failureOrNull, isA<ConnectionFailure>());
    });

    test('pipe writes each chunk and counts the bytes', () async {
      final sink = _ListSink();
      final reply = StreamedResponse(
        status: 200,
        body: Stream.fromIterable([
          [1, 2],
          [3],
        ]),
      );
      expect((await reply.pipe(sink)).valueOrNull, 3);
      expect(sink.bytes, [1, 2, 3]);
    });

    test('assertStatus and assertSuccess discard the body of a wrong status', () async {
      var cancelled = false;
      final controller = StreamController<List<int>>(onCancel: () => cancelled = true);
      final reply = StreamedResponse(status: 404, body: controller.stream);
      final result = await reply.assertSuccess();
      expect(result.failureOrNull, isA<StatusFailure>());
      expect((result.failureOrNull! as StatusFailure).status, 404);
      expect(cancelled, isTrue);
      const ok = StreamedResponse(status: 200, body: Stream.empty());
      expect((await ok.assertStatus(200)).valueOrNull, same(ok));
      expect((await ok.assertSuccess()).valueOrNull, same(ok));
    });

    test('bodyLength gives the number of bytes that the body gives', () {
      int? length({
        int? announced = 10,
        String method = 'GET',
        int status = 200,
        Headers headers = const Headers.empty(),
      }) => StreamedResponse.bodyLength(announced: announced, method: method, status: status, headers: headers);
      expect(length(), 10);
      expect(length(announced: null), isNull);
      expect(length(method: 'HEAD'), 0);
      expect(length(method: 'head'), 0);
      expect(length(status: 204), 0);
      expect(length(status: 304), 0);
      expect(length(status: 101), 0);
      expect(length(headers: Headers.of({'Content-Encoding': 'gzip'})), isNull);
      expect(length(headers: Headers.of({'Content-Encoding': 'br'})), isNull);
      expect(length(headers: Headers.of({'Content-Encoding': 'identity'})), 10);
    });

    test('a second read or pipe gives a clear failure', () async {
      final reply = StreamedResponse(status: 200, body: Stream.value([1]));
      expect((await reply.read()).valueOrNull?.bytes, [1]);
      expect((await reply.read()).failureOrNull?.message, contains('read before'));
      expect((await reply.pipe(_ListSink())).failureOrNull?.message, contains('read before'));
      await reply.discard();
    });

    test('head has the status and the headers but no body', () {
      final reply = StreamedResponse(
        status: 206,
        headers: Headers.of({'Content-Range': 'bytes 0-1/9'}),
        body: const Stream.empty(),
      );
      expect(reply.head.status, 206);
      expect(reply.head.headers.first('content-range'), 'bytes 0-1/9');
      expect(reply.head.bytes, isEmpty);
    });
  });

  group('Request.stream', () {
    test('a wire that cannot stream gives the full body as a stream', () async {
      final result = await Request(
        uri: base,
        wire: FakeWire(response: DefaultResponse.text(status: 200, body: 'full')),
      ).stream();
      expect((await result.valueOrNull!.read()).valueOrNull?.text.valueOrNull, 'full');
    });

    test('a stream wire gives each chunk as it arrives', () async {
      final wire = _ChunkWire(['a', 'b', 'c'], gap: const Duration(milliseconds: 10));
      final reply = (await Request(uri: base, wire: wire).stream()).valueOrNull!;
      final chunks = await reply.body.map(utf8.decode).toList();
      expect(chunks, ['a', 'b', 'c']);
    });

    test('a wire that throws gives an UnexpectedFailure', () async {
      final result = await Request(uri: base, wire: const _ThrowingWire()).stream();
      expect(result.failureOrNull, isA<UnexpectedFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
    });
  });
}

final class _ThrowingWire implements Wire {
  const _ThrowingWire();

  @override
  Future<Result<Response>> send(Request request) => throw StateError('broken');
}

final class _ListSink implements StreamConsumer<List<int>> {
  final List<int> bytes = [];
  var closed = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(bytes.addAll);

  @override
  Future<void> close() async => closed = true;
}

