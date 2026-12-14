import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

/// A transport that streams [chunks] with a [gap] between them.
///
/// It obeys the cancel token of the request. It gives a 503 reply for the
/// first [busy] requests.
final class _ChunkWire implements StreamWire {
  _ChunkWire(this.chunks, {this.gap = Duration.zero, this.busy = 0});

  final List<String> chunks;
  final Duration gap;
  int busy;
  var calls = 0;
  var cancelled = 0;

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    calls++;
    if (busy > 0) {
      busy--;
      return Ok(StreamedResponse(status: 503, body: Stream.value(utf8.encode('busy'))));
    }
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

    test('pipe discards the body if the sink fails before it reads', () async {
      var cancelled = false;
      final body = StreamController<List<int>>(onCancel: () => cancelled = true);
      final reply = StreamedResponse(status: 200, body: body.stream);
      final result = await reply.pipe(_FailingSink());
      expect(result.failureOrNull, isA<SinkFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
      expect(cancelled, isTrue);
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

  group('Api.stream with wires', () {
    test('passes through the wires that change the request', () async {
      final mock = MkWire()..next(MkAnswer.text(200, 'ok'));
      final logs = <Object?>[];
      final api = Api(base: base, wire: mock)
          .through(UserAgentWire.decorator(agent: 'Test/1'))
          .through(TokenAuthWire.decorator(token: () => const Ok('t')))
          .through(VerboseWire.decorator(log: logs.add));
      final reply = (await api.stream('files/a')).valueOrNull!;
      expect((await reply.read()).valueOrNull?.text.valueOrNull, 'ok');
      final query = mock.take().valueOrNull!;
      expect(query, allOf(hasHeader('user-agent', ['Test/1']), hasHeader('authorization', ['Bearer t'])));
      expect(logs.last, contains('<stream>'));
    });

    test('RetryWire discards the body of a 503 and sends again', () async {
      final wire = _ChunkWire(['done'], busy: 2);
      final api = Api(base: base, wire: wire).through(
        RetryWire.decorator(
          delay: Duration.zero,
          jitter: Duration.zero,
          retryWhen: (result) => switch (result) {
            Ok(value: Response(status: 503)) => true,
            _ => false,
          },
        ),
      );
      final reply = (await api.stream('a')).valueOrNull!;
      expect(reply.status, 200);
      expect((await reply.read()).valueOrNull?.text.valueOrNull, 'done');
      expect(wire.calls, 3);
    });

    test('AutoRedirectingWire follows a redirect', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(status: 302, headers: Headers.of({'Location': '/b'})),
          condition: hasPath('/a'),
        )
        ..next(MkAnswer.text(200, 'b'), condition: hasPath('/b'));
      final api = Api(base: base, wire: mock).through(AutoRedirectingWire.decorator());
      final reply = (await api.stream('a')).valueOrNull!;
      expect((await reply.read()).valueOrNull?.text.valueOrNull, 'b');
    });

    test('a cancel during the body gives a CancelledFailure in the body', () async {
      final wire = _ChunkWire(['a', 'b', 'c'], gap: const Duration(milliseconds: 30));
      final token = CancelToken();
      final reply = (await Api(base: base, wire: wire).stream('a', cancelToken: token)).valueOrNull!;
      Timer(const Duration(milliseconds: 45), token.cancel);
      final result = await reply.read();
      expect(result.failureOrNull, isA<CancelledFailure>());
    });

    test('OneMinuteWire stops a slow body with a TimeoutFailure', () async {
      final wire = _ChunkWire(['a', 'b', 'c'], gap: const Duration(milliseconds: 50));
      final api = Api(base: base, wire: wire).through(OneMinuteWire.decorator(limit: const Duration(milliseconds: 70)));
      final reply = (await api.stream('a')).valueOrNull!;
      expect((await reply.read()).failureOrNull, isA<TimeoutFailure>());
    });

    test('a caching wire reads the full body and the stream still works', () async {
      final mock = MkWire()..next(MkAnswer.text(200, 'kept'));
      final api = Api(base: base, wire: mock).through(CachingWire.decorator());
      for (var i = 0; i < 2; i++) {
        final reply = (await api.stream('a')).valueOrNull!;
        expect((await reply.read()).valueOrNull?.text.valueOrNull, 'kept');
      }
      expect(mock.queries, 1);
    });
  });

  group('saveTo', () {
    late Directory temp;

    setUp(() async => temp = await Directory.systemTemp.createTemp('treble-save'));
    tearDown(() => temp.delete(recursive: true));

    for (final mode in ['600', '640', '644']) {
      test('keeps the mode $mode of a file that exists', () async {
        final file = File('${temp.path}/secret.bin')..writeAsStringSync('old');
        expect((await Process.run('chmod', [mode, file.path])).exitCode, 0);
        final before = (await file.stat()).modeString();
        final reply = StreamedResponse(status: 200, body: Stream.value(utf8.encode('new')));
        expect((await reply.saveTo(file)).valueOrNull, 3);
        expect(file.readAsStringSync(), 'new');
        expect((await file.stat()).modeString(), before);
      }, skip: Platform.isLinux || Platform.isMacOS ? false : 'POSIX modes only');
    }

    test('writes the body to a file', () async {
      final wire = _ChunkWire(['ab', 'cd']);
      final file = File('${temp.path}/out.txt');
      final saved = await Api(base: base, wire: wire).stream('a').flatMap((reply) => reply.saveTo(file));
      expect(saved.valueOrNull, 4);
      expect(await file.readAsString(), 'abcd');
    });

    test('deletes the incomplete file after a failure', () async {
      final wire = _ChunkWire(['a', 'b', 'c'], gap: const Duration(milliseconds: 30));
      final token = CancelToken();
      final file = File('${temp.path}/partial.txt');
      final pending = Api(base: base, wire: wire).stream('a', cancelToken: token).flatMap((r) => r.saveTo(file));
      Timer(const Duration(milliseconds: 45), token.cancel);
      expect((await pending).failureOrNull, isA<CancelledFailure>());
      expect(file.existsSync(), isFalse);
    });

    test('two saves of one file at the same time do not mix their bytes', () async {
      final file = File('${temp.path}/same.bin');
      final first = StreamController<List<int>>();
      final second = StreamController<List<int>>();
      // Both calls choose their temporary file now, in the same moment.
      final saves = Future.wait([
        StreamedResponse(status: 200, body: first.stream).saveTo(file),
        StreamedResponse(status: 200, body: second.stream).saveTo(file),
      ]);
      for (var i = 0; i < 20; i++) {
        first.add(List.filled(1000, 1));
        second.add(List.filled(500, 2));
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await first.close();
      await second.close();
      final results = await saves;
      // On Windows, the second rename to the same file can fail. Then that
      // save gives a SinkFailure, and the file keeps the bytes of the other.
      expect(results.first.valueOrNull ?? results.first.failureOrNull, anyOf(20000, isA<SinkFailure>()));
      expect(results.last.valueOrNull ?? results.last.failureOrNull, anyOf(10000, isA<SinkFailure>()));
      expect(results.where((r) => r.isOk), isNotEmpty);
      final bytes = await file.readAsBytes();
      expect(bytes.toSet(), hasLength(1));
      expect(bytes, hasLength(bytes.first == 1 ? 20000 : 10000));
      expect(temp.listSync(), hasLength(1));
    });

    test('saveTo gives a SinkFailure that is not retryable', () async {
      final reply = StreamedResponse.of(DefaultResponse(status: 200, bytes: [1, 2, 3]));
      final missing =
          '${Directory.systemTemp.path}/treble-no-such-dir-${DateTime.now().microsecondsSinceEpoch}/out.bin';
      final result = await reply.saveTo(File(missing));
      expect(result.failureOrNull, isA<SinkFailure>());
      expect(result.failureOrNull?.retryable, isFalse);
    });

    test('saveTo keeps the old file if the transfer fails', () async {
      final dir = await Directory.systemTemp.createTemp('treble');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/report.pdf')..writeAsStringSync('old');
      final failed = StreamedResponse(status: 200, body: Stream<List<int>>.error(const ConnectionFailure('reset')));
      expect((await failed.saveTo(file)).isErr, isTrue);
      expect(file.readAsStringSync(), 'old');
      expect(dir.listSync(), hasLength(1));
      final good = StreamedResponse(status: 200, body: Stream.value(utf8.encode('new')));
      expect((await good.saveTo(file)).valueOrNull, 3);
      expect(file.readAsStringSync(), 'new');
      expect(dir.listSync(), hasLength(1));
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

final class _FailingSink implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) async => throw const FileSystemException('cannot open');

  @override
  Future<void> close() async {}
}
