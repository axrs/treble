import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/treble.dart';

void main() {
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
  });
}
