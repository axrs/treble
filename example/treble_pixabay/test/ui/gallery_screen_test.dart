import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:treble/treble.dart';
import 'package:treble_pixabay/src/pixabay/failures.dart';
import 'package:treble_pixabay/src/pixabay/faults.dart';
import 'package:treble_pixabay/src/pixabay/photos.dart';
import 'package:treble_pixabay/src/pixabay/pixabay_client.dart';
import 'package:treble_pixabay/src/ui/failure_view.dart';
import 'package:treble_pixabay/src/ui/gallery_screen.dart';
import 'package:treble_pixabay/src/ui/thumbnail.dart';

import '../support/fixtures.dart';

void main() {
  late HeldWire held;
  late PixabayClient client;

  /// The image requests, as against the gallery requests.
  List<HeldRequest> images() => [
    for (final r in held.requests)
      if (r.request.uri.path.startsWith('/get/')) r,
  ];

  /// A page of [count] images, with the ids from [from].
  Map<String, Object?> pageOf(int count, {int from = 1}) => hitsJson(ids(count, from: from), totalHits: 1000);

  setUp(() {
    held = HeldWire();
    client = PixabayClient(
      transport: held.wire,
      apiKey: 'key',
    );
  });

  Widget app(Widget home) => MaterialApp(home: home);

  group('PhotoThumbnail', () {
    final item = Photo(
      id: 1,
      tags: 'cat',
      user: 'u',
      pageUrl: Uri.parse('https://pixabay.com/photos/1/'),
      webformatUrl: Uri.parse('https://pixabay.com/get/g1_640.jpg'),
    );

    testWidgets('shows the image when the download is complete', (tester) async {
      await tester.pumpWidget(app(PhotoThumbnail(client: client, item: item)));
      expect(find.byKey(const ValueKey('loading')), findsOneWidget);

      held.requests.single.reply(Ok(DefaultResponse(status: 200, bytes: tinyPng)));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('image')), findsOneWidget);
    });

    testWidgets('cancels the download when the tile leaves the tree', (tester) async {
      await tester.pumpWidget(app(PhotoThumbnail(client: client, item: item)));
      final download = held.requests.single;
      expect(download.cancelled, isFalse);

      await tester.pumpWidget(app(const SizedBox()));

      expect(download.cancelled, isTrue);
      expect(client.meter.cancelled, 1);
      expect(client.meter.inFlight, 0);
    });

    testWidgets('shows a retry button after a failure', (tester) async {
      await tester.pumpWidget(app(PhotoThumbnail(client: client, item: item)));
      held.requests.single.reply(Ok(DefaultResponse.text(status: 404, body: '')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('retry')));
      await tester.pump();

      expect(held.requests, hasLength(2));
    });
  });

  group('GalleryScreen', () {
    testWidgets('loads the grid and gets each visible thumbnail', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.json(pageOf(6));
      await tester.pump();

      expect(find.byType(PhotoThumbnail), findsNWidgets(6));
      expect(images(), hasLength(6));
    });

    testWidgets('scrolling cancels the downloads of tiles that leave the screen', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.json(pageOf(200));
      await tester.pump();
      final first = images().first;
      expect(first.request.uri.path, '/get/g1_340.jpg');

      await tester.drag(find.byType(GridView), const Offset(0, -3000));
      await tester.pump();

      expect(first.cancelled, isTrue);
      expect(client.meter.cancelled, greaterThan(0));
      // Only tiles near the screen have a download in progress.
      expect(images().where((r) => !r.done).length, lessThan(60));
    });

    testWidgets('scrolling near the end gets the next page', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.json(pageOf(30));
      await tester.pump();
      await tester.pump(); // The post-frame callback asks for page 1.

      await tester.drag(find.byType(GridView), const Offset(0, -5000));
      await tester.pump();
      await tester.pump();

      final pages = [
        for (final r in held.requests)
          if (r.request.uri.path == '/api/') r.request.uri.queryParameters['page'],
      ];
      expect(pages, ['1', '2']);
    });

    testWidgets('typing searches after the debounce and cancels the old tiles', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.json(pageOf(6, from: 1));
      await tester.pump();
      final viralTiles = images();

      await tester.enterText(find.byKey(const ValueKey('search')), 'otters');
      await tester.pump(const Duration(milliseconds: 200));
      expect(held.requests.where((r) => r.request.uri.queryParameters['q'] == 'otters'), isEmpty);

      await tester.pump(const Duration(milliseconds: 200));
      final search = held.requests.last;
      expect(search.request.uri.queryParameters['q'], 'otters');

      search.json(pageOf(3, from: 1001));
      await tester.pump();

      expect(viralTiles.every((r) => r.cancelled), isTrue);
      expect(find.byType(PhotoThumbnail), findsNWidgets(3));
    });
  });

  group('failures', () {
    Ok<Response> rateLimited(int seconds) => Ok(
      DefaultResponse.text(
        status: 429,
        body: 'API rate limit exceeded',
        headers: Headers.of({
          'Content-Type': 'text/plain',
          'X-RateLimit-Limit': '100',
          'X-RateLimit-Remaining': '0',
          'X-RateLimit-Reset': '$seconds',
        }),
      ),
    );

    test('each kind of failure has its own title', () {
      final titles = {
        const RateLimitFailure(429, 'slow down'): 'Pixabay rate limit reached',
        const RateLimitFailure(429, 'held', local: true): 'Pixabay rate limit reached',
        const PixabayFailure(503, 'busy'): 'Pixabay has a problem',
        const PixabayFailure(404, 'gone'): 'Pixabay refused the request',
        const ConnectionFailure('down'): 'No connection',
        const TimeoutFailure('slow'): 'Pixabay took too long',
        const DecodeFailure('not json'): 'Unexpected reply from Pixabay',
        const UnexpectedFailure('bug'): 'Something went wrong',
      };
      for (final MapEntry(key: failure, value: title) in titles.entries) {
        expect(describeFailure(failure).title, title, reason: '$failure');
      }
    });

    testWidgets('a rate limit of the first page counts down, then tries again', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.reply(rateLimited(5));
      await tester.pump();

      expect(find.text('Pixabay rate limit reached'), findsOneWidget);
      expect(find.text('Trying again in 5 s'), findsOneWidget);
      final button = tester.widget<FilledButton>(find.byKey(const ValueKey('retry-page')));
      expect(button.onPressed, isNull, reason: 'no retry while the limit lasts');

      await tester.pump(const Duration(seconds: 5));
      expect(held.requests, hasLength(2), reason: 'the feed tried again by itself');

      held.requests.last.json(pageOf(3));
      await tester.pump();
      expect(find.byType(PhotoThumbnail), findsNWidgets(3));
    });

    testWidgets('a failure of a later page keeps the posts and shows a banner', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      held.requests.single.json(pageOf(4));
      await tester.pump();
      await tester.pump(); // The grid asks for page 1.

      final page1 = held.requests.lastWhere((r) => r.request.uri.path == '/api/');
      page1.reply(const Err(TimeoutFailure('The request time was too long.')));
      await tester.pump(const Duration(milliseconds: 400)); // RetryWire waits, then sends again.
      held.requests.lastWhere((r) => r.request.uri.path == '/api/').reply(const Err(TimeoutFailure('slow')));
      await tester.pump();

      expect(find.byType(FailureBanner), findsOneWidget);
      expect(find.text('Pixabay took too long'), findsOneWidget);
      expect(find.byType(PhotoThumbnail), findsNWidgets(4));

      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(held.requests.last.request.uri.queryParameters['page'], '2');
    });

    testWidgets('the debug menu shows only with a FaultInjector', (tester) async {
      await tester.pumpWidget(app(GalleryScreen(client: client)));
      expect(find.byKey(const ValueKey('faults')), findsNothing);

      final faults = FaultInjector();
      client = PixabayClient(
        transport: held.wire,
        apiKey: 'key',
        faults: faults,
      );
      await tester.pumpWidget(app(GalleryScreen(key: const ValueKey('debug'), client: client)));
      held.requests.last.json(pageOf(4));
      await tester.pump();

      // The tiles show spinners, so the test pumps fixed times, not
      // pumpAndSettle.
      await tester.tap(find.byKey(const ValueKey('faults')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text(Fault.badKey.label).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // Page 1 was in flight before the fault. Its reply asks for page 2,
      // and page 2 gets the fault.
      held.requests.lastWhere((r) => r.request.uri.path == '/api/').json(pageOf(4, from: 2001));
      await tester.pump();
      await tester.pump();

      expect(find.text('Pixabay refused the API key'), findsOneWidget);
      // Dispose the screen, so that no timer of the snack bar stays.
      await tester.pumpWidget(const SizedBox());
    });
  });
}
