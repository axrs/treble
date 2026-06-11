import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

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
