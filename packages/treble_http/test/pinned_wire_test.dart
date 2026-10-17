import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

void main() {
  late HttpServer secure;
  late Uri home;
  late int served;
  List<int> fixture(String name) => File('../../test/fixtures/$name').readAsBytesSync();

  setUp(() async {
    served = 0;
    final context = SecurityContext()
      ..useCertificateChain('../../test/fixtures/cert.pem')
      ..usePrivateKey('../../test/fixtures/key.pem');
    secure = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    secure.listen((request) {
      served++;
      request.response.write('secret');
      unawaited(request.response.close());
    });
    home = Uri.parse('https://127.0.0.1:${secure.port}/');
  });

  tearDown(() => secure.close(force: true));

  group('HttpWire inside PinnedWire', () {
    // A client of the zone that does not use dart:io, as a
    // `CupertinoClient` of an app.
    late int mocked;
    http.Client zoneClient() => MockClient((_) async {
      mocked++;
      return http.Response('from the zone client', 200);
    });

    setUp(() => mocked = 0);

    for (final connect in [null, const Duration(seconds: 5)]) {
      test('uses dart:io with the pins, not the client of runWithClient (connect: $connect)', () async {
        Future<Result<Response>> fetch(String pin) => http.runWithClient(
          () => Request(
            uri: home,
            wire: const HttpWire(),
            timeouts: Timeouts(connect: connect),
          ).through(PinnedWire.decorator(certificates: [fixture(pin)])).fetch(),
          zoneClient,
        );
        final refused = await fetch('other_cert.pem');
        expect(refused.failureOrNull, isA<ConnectionFailure>());
        expect(served, 0);
        final accepted = await fetch('cert.pem');
        expect(accepted.valueOrNull?.text.valueOrNull, 'secret');
        expect(mocked, 0);
      });
    }

    test('outside the wire, HttpWire still uses the client of runWithClient', () async {
      final result = await http.runWithClient(
        () => Request(uri: home, wire: const HttpWire()).fetch(),
        zoneClient,
      );
      expect(result.valueOrNull?.text.valueOrNull, 'from the zone client');
      expect(mocked, 1);
    });

    test('a transport that follows redirects by itself sends nothing', () async {
      for (final decorator in <WireDecorator>[
        PinnedWire.decorator(certificates: [fixture('cert.pem')]),
        HttpsOnlyWire.decorator(),
      ]) {
        final result = await Request(
          uri: home,
          wire: const HttpWire(followRedirects: true),
        ).through(decorator).fetch();
        expect(result.failureOrNull, isA<InvalidRequestFailure>());
      }
      expect(served, 0);
    });
  });

  group('SharedClient with PinnedWire.httpClient', () {
    setUp(() {
      // Overrides of the app that accept each certificate.
      HttpOverrides.global = _AcceptAll();
      addTearDown(() => HttpOverrides.global = null);
    });

    Future<Result<Response>> fetch(String pin) async {
      final shared = SharedClient(
        create: () => abortableIoClient(PinnedWire.httpClient(certificates: [fixture(pin)]).valueOrNull!),
      );
      try {
        return await Request(
          uri: home,
          wire: HttpWire(client: shared.client),
        ).fetch();
      } finally {
        await shared.close();
      }
    }

    test('keeps the pins under an HttpOverrides.global', () async {
      final refused = await fetch('other_cert.pem');
      expect(refused.failureOrNull, isA<ConnectionFailure>());
      expect(served, 0);
      final accepted = await fetch('cert.pem');
      expect(accepted.valueOrNull?.text.valueOrNull, 'secret');
    });
  });
}

/// Overrides that make each `HttpClient` accept each certificate.
final class _AcceptAll extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..badCertificateCallback = (_, _, _) => true;
}
