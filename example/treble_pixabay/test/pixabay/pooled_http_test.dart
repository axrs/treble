// A test over real HTTP. It uses Treble's MkServerContainer, a local server
// with the same prepared answers as MkWire, and the pooled HttpWire of the
// app. This file has no testWidgets: a widget test replaces dart:io HTTP
// with a fake.
import 'package:flutter_test/flutter_test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_pixabay/src/pixabay/failures.dart';
import 'package:treble_pixabay/src/pixabay/photos.dart';
import 'package:treble_pixabay/src/pixabay/pixabay_client.dart';

import '../support/fixtures.dart';

void main() {
  late MkServerContainer server;
  late Uri home;
  late PixabayClient client;

  setUp(() async {
    server = MkServerContainer();
    home = (await server.start()).valueOrNull!;
    // A pooled client like the app has, with the local server as the API.
    client = PixabayClient.pooled(apiKey: 'my-key', apiBase: home.appendPath('api/'));
  });

  tearDown(() async {
    await client.close();
    await server.stop();
  });

  Photo photoOn(Uri home) => Photo(
    id: 1,
    tags: 'cat',
    user: 'u',
    pageUrl: home.appendPath('photos/1/'),
    webformatUrl: home.appendPath('get/g1_640.jpg'),
  );

  test('the pooled client gets a page and an image, and the caches answer repeats', () async {
    server
      ..next(
        MkAnswer.json(200, hitsJson([1, 2])),
        condition: allOf(hasPath('/api/'), hasQuery('key', ['my-key']), hasQuery('q', ['cats'])),
      )
      ..next(MkAnswer(status: 200, body: tinyPng), condition: hasPath('/get/g1_340.jpg'));

    final page = await client.search(query: 'cats');
    final image = await client.thumbnail(photoOn(home));
    // Again: the caches answer, and the server gets nothing.
    await client.search(query: 'cats');
    await client.thumbnail(photoOn(home));

    expect(page.valueOrNull?.items, hasLength(2));
    expect(image.valueOrNull, tinyPng);
    expect(server.queries, 2);
    expect(client.meter.sent, 2);
    expect(client.meter.cacheHits, 2);
    expect(server, allAnswersUsed);
  });

  test('a real 429 with the headers of Pixabay gives a RateLimitFailure', () async {
    server.next(
      MkAnswer.text(429, 'API rate limit exceeded').copyWith(
        headers: Headers.of({'X-RateLimit-Limit': '100', 'X-RateLimit-Remaining': '0', 'X-RateLimit-Reset': '12'}),
      ),
    );

    final page = await client.search(query: 'cats');

    expect(
      page.failureOrNull,
      isA<RateLimitFailure>().having((f) => f.retryAfter, 'retryAfter', const Duration(seconds: 12)),
    );
  });
}
