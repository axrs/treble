import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_dio/treble_dio.dart';

void main() {
  final big = List.filled(5000, 'treble ').join();
  late MkServerContainer container;
  late Uri home;

  setUp(() async {
    container = MkServerContainer();
    home = (await container.start()).valueOrNull!;
  });
  tearDown(() => container.stop());

  test('DioWire sends a gzip body as bytes and as a stream', () async {
    container.next(MkAnswer(), count: 2);
    await Request(uri: home, method: HttpMethod.post, body: GzipBody(TextBody(big)), wire: const DioWire()).fetch();
    await Request(
      uri: home,
      method: HttpMethod.post,
      body: GzipBody(StreamBody(Stream.value(utf8.encode(big)))),
      wire: const DioWire(),
    ).fetch();
    for (final query in container.takeAll(answer: anything).valueOrNull!) {
      expect(query, allOf(hasHeader('content-encoding', ['gzip']), hasBody(big)));
      expect(query.body.length, lessThan(big.length));
    }
  });

  test('DioWire decodes a gzip response', () async {
    container.next(
      MkAnswer(headers: Headers.of({'Content-Encoding': 'gzip'}), body: gzip.encode(utf8.encode(big))),
    );
    final response = (await Request(uri: home, wire: const DioWire()).fetch()).valueOrNull!;
    expect(response.text.valueOrNull, big);
    expect(container.take().valueOrNull, hasHeader('accept-encoding', [contains('gzip')]));
  });
}
