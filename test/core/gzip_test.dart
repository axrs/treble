import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test/v1');
  final big = List.filled(5000, 'treble ').join();

  group('GzipBody', () {
    test('compresses bytes and keeps the content type', () {
      final encoded = GzipBody(JsonBody({'text': big})).encode().valueOrNull!;
      expect(encoded.contentEncoding, 'gzip');
      expect(encoded.contentType, startsWith('application/json'));
      expect(encoded.length, lessThan(big.length));
      expect(jsonDecode(utf8.decode(gzip.decode(encoded.bytes!))), {'text': big});
    });

    test('keeps a stream as a stream with no known length', () async {
      final body = GzipBody(StreamBody(Stream.value(utf8.encode(big)), length: big.length));
      expect(body.repeatable, isFalse);
      final encoded = body.encode().valueOrNull!;
      expect(encoded.length, isNull);
      final compressed = await encoded.stream!.expand((chunk) => chunk).toList();
      expect(utf8.decode(gzip.decode(compressed)), big);
    });

    test('refuses a body that has a content encoding already, and a wrong level', () {
      expect(const GzipBody(GzipBody(TextBody('a'))).encode().failureOrNull, isA<InvalidRequestFailure>());
      expect(const GzipBody(TextBody('a'), level: 0).encode().failureOrNull, isA<InvalidRequestFailure>());
      expect(const GzipBody(TextBody('a'), level: 10).encode().failureOrNull, isA<InvalidRequestFailure>());
    });

    test('MkWire records the header and decodes the body for the matchers', () async {
      final mock = MkWire()..next(MkAnswer());
      await Api(base: base, wire: mock).post('reports', body: GzipBody(JsonBody({'text': big})));
      final query = mock.take().valueOrNull!;
      expect(query, allOf(hasHeader('content-encoding', ['gzip']), hasJson({'text': big})));
      expect(query.body.length, lessThan(big.length));
      expect(utf8.decode(query.decodedBody.valueOrNull!), contains('treble'));
    });

    test('a Content-Encoding header of the request replaces the body value', () async {
      final mock = MkWire()..next(MkAnswer());
      await Api(base: base, wire: mock).post(
        'raw',
        body: const GzipBody(TextBody('a')),
        headers: Headers.of({'Content-Encoding': 'x-gzip'}),
      );
      expect(mock.take().valueOrNull, allOf(hasHeader('content-encoding', ['x-gzip']), hasBody('a')));
    });
  });

  group('HttpWire with gzip', () {
    late MkServerContainer container;
    late Uri home;

    setUp(() async {
      container = MkServerContainer();
      home = (await container.start()).valueOrNull!;
    });
    tearDown(() => container.stop());

    test('sends a gzip body as bytes and as a stream', () async {
      container.next(MkAnswer(), count: 2);
      await Request(uri: home, method: HttpMethod.post, body: GzipBody(TextBody(big)), wire: const HttpWire()).fetch();
      await Request(
        uri: home,
        method: HttpMethod.post,
        body: GzipBody(StreamBody(Stream.value(utf8.encode(big)))),
        wire: const HttpWire(),
      ).fetch();
      for (final query in container.takeAll(answer: anything).valueOrNull!) {
        expect(query, allOf(hasHeader('content-encoding', ['gzip']), hasBody(big)));
        expect(query.body.length, lessThan(big.length));
      }
    });

    test('asks for gzip and decodes a gzip response', () async {
      container.next(
        MkAnswer(
          headers: Headers.of({'Content-Encoding': 'gzip', 'Content-Type': 'text/plain; charset=utf-8'}),
          body: gzip.encode(utf8.encode(big)),
        ),
      );
      final response = (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
      expect(response.text.valueOrNull, big);
      expect(response.headers.first('content-encoding'), 'gzip');
      expect(container.take().valueOrNull, hasHeader('accept-encoding', [contains('gzip')]));
    });
  });

  group('GzipRequestWire', () {
    late MkWire mock;
    late Api api;

    setUp(() {
      mock = MkWire()..next(MkAnswer(), count: 10);
      api = Api(base: base, wire: mock).through(GzipRequestWire.decorator(minBytes: 100));
    });

    String? encoding() => mock.take().valueOrNull?.headers.first('content-encoding');

    test('compresses a large body and keeps a small body', () async {
      await api.post('a', body: TextBody(big));
      expect(encoding(), 'gzip');
      await api.post('a', body: const TextBody('small'));
      expect(encoding(), isNull);
    });

    test('does not change an empty body, a header, or a GzipBody', () async {
      await api.get('a');
      expect(encoding(), isNull);
      await api.post('a', body: TextBody(big), headers: Headers.of({'Content-Encoding': 'identity'}));
      expect(encoding(), 'identity');
      await api.post('a', body: GzipBody(TextBody(big), level: 9));
      expect(encoding(), 'gzip');
    });

    test('compresses a stream with no known length, and keeps a short stream', () async {
      await api.post('a', body: StreamBody(Stream.value(utf8.encode('tiny'))));
      expect(mock.take().valueOrNull, allOf(hasHeader('content-encoding', ['gzip']), hasBody('tiny')));
      await api.post('a', body: StreamBody(Stream.value(utf8.encode('tiny')), length: 4));
      expect(encoding(), isNull);
    });

    test('GzipRequestWire sends a read-once body with a content encoding unchanged', () async {
      final mock = MkWire()..next(MkAnswer());
      final result = await Request(
        uri: base,
        method: HttpMethod.post,
        body: _EncodedOnce(),
        wire: mock,
      ).through(GzipRequestWire.decorator(minBytes: 0)).fetch();
      expect(result.valueOrNull?.status, 200);
      final query = mock.take().valueOrNull!;
      expect(query.headers.first('content-encoding'), 'br');
      expect(query.body, [1, 2, 3]);
    });

    test('keeps a small read-once body, and compresses a large one', () async {
      await api.post('a', body: _TextOnce('small'));
      expect(mock.take().valueOrNull, allOf(hasHeader('content-encoding', isEmpty), hasBodyBytes('small'.codeUnits)));
      await api.post('a', body: _TextOnce(big));
      expect(mock.take().valueOrNull, allOf(hasHeader('content-encoding', ['gzip']), hasBody(big)));
    });

    test('GzipRequestWire removes a Content-Length header', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: base,
        method: HttpMethod.post,
        body: TextBody('a' * 5000),
        headers: Headers.of({'Content-Length': '5000'}),
        wire: mock,
      ).through(GzipRequestWire.decorator()).fetch();
      final query = mock.take().valueOrNull!;
      expect(query.headers.contains('content-length'), isFalse);
      expect(query.headers.first('content-encoding'), 'gzip');
    });
  });

  group('MkWire answers', () {
    test('decompresses a gzip answer, as a client does', () async {
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Content-Encoding': 'gzip'}), body: gzip.encode(utf8.encode('hello'))));
      final response = (await Request(uri: base, wire: mock).fetch()).valueOrNull!;
      expect(response.text.valueOrNull, 'hello');
    });

    test('gives a DecodeFailure for an answer that is not gzip data', () async {
      final mock = MkWire()..next(MkAnswer(headers: Headers.of({'Content-Encoding': 'gzip'}), body: [1, 2, 3]));
      expect((await Request(uri: base, wire: mock).fetch()).failureOrNull, isA<DecodeFailure>());
    });
  });
}

/// A body that can give its data one time only, and that is encoded already.
final class _EncodedOnce extends RequestBody {
  @override
  bool get repeatable => false;

  @override
  Result<EncodedBody> encode() => const Ok(EncodedBody.bytes([1, 2, 3], contentEncoding: 'br'));
}

/// A body of text that can give its data one time only.
final class _TextOnce extends RequestBody {
  _TextOnce(this.text);

  final String text;

  @override
  bool get repeatable => false;

  @override
  Result<EncodedBody> encode() => Ok(EncodedBody.bytes(utf8.encode(text)));
}
