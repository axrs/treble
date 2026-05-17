import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/treble.dart';

void main() {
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
}

final class _ListSink implements StreamConsumer<List<int>> {
  final List<int> bytes = [];
  var closed = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(bytes.addAll);

  @override
  Future<void> close() async => closed = true;
}
