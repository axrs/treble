import 'dart:async';
import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

/// Shows the wires that stop a person in the middle (MITM) of the
/// connection.
///
/// The example starts three local servers:
///
/// - `api`, an HTTPS server with the test certificate. It stands for your
///   server. The app pins its certificate.
/// - `interceptor`, an HTTPS server with a different certificate. It stands
///   for a person in the middle. In a real attack, the network sends the
///   requests for your server to it. Here, the app sends to its address.
/// - `plain`, an HTTP server with no TLS.
///
/// Each server records the `Authorization` header of each request that it
/// gets. Thus the example shows where the token goes.
///
/// Run it from `packages/treble_http`:
///
/// ```text
/// dart run example/mitm_protection_example.dart
/// ```
Future<void> main() => run(Platform.script.resolve('../../../test/fixtures/'));

/// Runs each step with the certificates in [fixtures], and prints the
/// results.
Future<void> run(Uri fixtures) async {
  final servers = await Servers.start(fixtures);
  final pin = File.fromUri(fixtures.resolve('cert.pem')).readAsBytesSync();
  final pins = PinnedWire.decorator(certificates: [pin]);
  final api = protectedApi(servers.api, pins);

  // 1. The pinned server gets the request and the token.
  report('1. Your server', await api.get('hello'));

  // 2. An address without TLS. The plain server gets nothing.
  report('2. An http address', await protectedApi(servers.plain, pins).get('hello'));

  // 3. Your server redirects to http. AutoRedirectingWire returns the
  //    redirect, and does not send the request without TLS.
  report('3. A redirect to http', await api.get('old'));

  // 4. A person in the middle with a certificate that the device trusts,
  //    for example from a root certificate that a company added. The
  //    default checks of TLS accept it. Only the pins stop it.
  final interceptorCertificate = File.fromUri(fixtures.resolve('other_cert.pem')).readAsBytesSync();
  final unpinned = Api(
    base: servers.interceptor,
    wire: const HttpWire(),
  ).through(HttpsOnlyWire.decorator()).through(TokenAuthWire.decorator(token: token));
  report(
    '4a. A person in the middle, without pins',
    await onDeviceThatTrusts(interceptorCertificate, () => unpinned.get('hello')),
  );
  report(
    '4b. A person in the middle, with pins',
    await onDeviceThatTrusts(interceptorCertificate, () => protectedApi(servers.interceptor, pins).get('hello')),
  );

  // 5. PinnedWire does not change a client that you supply. Give a shared
  //    client the HttpClient of PinnedWire.httpClient. The device also
  //    trusts the person in the middle here, but the client keeps only the
  //    pins.
  await onDeviceThatTrusts(interceptorCertificate, () async {
    final shared = pinnedSharedClient([pin]);
    final pooled = Api(
      base: servers.api,
      wire: HttpWire(client: shared.client),
    );
    report('5a. A shared client with pins, your server', await pooled.get('hello'));
    report(
      '5b. A shared client with pins, a person in the middle',
      await pooled.copyWith(base: servers.interceptor).get('hello'),
    );
    await shared.close();
  });

  // Only step 4a, without pins, gave the token to the person in the middle.
  print('');
  print('The interceptor read these tokens: ${servers.tokens['interceptor']}');
  print('The plain server read these tokens: ${servers.tokens['plain']}');
  await servers.close();
}

/// The setup that this example recommends.
///
/// The transport is inside. Each call to `through` wraps the wires before
/// it. Thus:
///
/// 1. `HttpsOnlyWire` wraps the transport. It checks each request that goes
///    out, also each redirect.
/// 2. `PinnedWire` trusts only the pinned certificates, for each request
///    and each redirect inside it.
/// 3. `AutoRedirectingWire` does not follow a redirect from `https` to
///    `http`.
/// 4. `TokenAuthWire` adds the token last. Its token function does not run
///    inside `PinnedWire`. Thus a login request of the token function does
///    not get the pins of this `Api`. Give it its own `PinnedWire`.
///
/// Make [pins] one time, and use it for each `Api`. Then all wires share
/// one `SecurityContext`.
Api protectedApi(Uri base, WireDecorator pins) => Api(base: base, wire: const HttpWire())
    .through(HttpsOnlyWire.decorator())
    .through(pins)
    .through(AutoRedirectingWire.decorator())
    .through(TokenAuthWire.decorator(token: token));

/// Gives the access token of the example.
Result<String> token() => const Ok('SECRET');

/// Creates a shared client that trusts only [certificates].
///
/// The client accepts a server only if its certificate chain contains one
/// of [certificates]. `PinnedWire.httpClient` creates the `HttpClient`
/// itself. Thus an `HttpOverrides` of the app, for example one that trusts
/// more certificates, does not change it. It gives a failure only for
/// certificates that are not valid.
SharedClient pinnedSharedClient(List<List<int>> certificates) => SharedClient(
  create: () => abortableIoClient(PinnedWire.httpClient(certificates: certificates).valueOrNull!),
);

/// Runs [body] as on a device that also trusts [certificate].
///
/// Each `HttpClient` that [body] creates trusts the root certificates of
/// the device and [certificate]. This stands for a root certificate that a
/// user or a company added to the device.
Future<T> onDeviceThatTrusts<T>(List<int> certificate, Future<T> Function() body) {
  final parent = Zone.current;
  return HttpOverrides.runZoned(
    body,
    createHttpClient: (_) => parent.run(
      () => HttpClient(context: SecurityContext(withTrustedRoots: true)..setTrustedCertificatesBytes(certificate)),
    ),
  );
}

/// Prints the result of one step.
void report(String step, Result<Response> result) {
  final text = switch (result) {
    Ok(:final value) when value.status >= 300 && value.status < 400 =>
      'not followed: ${value.status} to ${value.headers.first('Location')}',
    Ok(:final value) => 'Ok ${value.status}: ${value.text.valueOr('')}',
    Err(:final failure) => 'refused: ${failure.runtimeType}',
  };
  print('$step: $text');
}

/// The three local servers of the example.
final class Servers {
  Servers._(this._api, this._interceptor, this._plain) {
    _serve(_api, 'api');
    _serve(_interceptor, 'interceptor');
    _serve(_plain, 'plain');
  }

  /// Starts the servers with the certificates in [fixtures].
  static Future<Servers> start(Uri fixtures) async {
    SecurityContext context(String certificate, String key) => SecurityContext()
      ..useCertificateChain(fixtures.resolve(certificate).toFilePath())
      ..usePrivateKey(fixtures.resolve(key).toFilePath());
    final loopback = InternetAddress.loopbackIPv4;
    return Servers._(
      await HttpServer.bindSecure(loopback, 0, context('cert.pem', 'key.pem')),
      await HttpServer.bindSecure(loopback, 0, context('other_cert.pem', 'other_key.pem')),
      await HttpServer.bind(loopback, 0),
    );
  }

  final HttpServer _api;
  final HttpServer _interceptor;
  final HttpServer _plain;

  /// The `Authorization` header of each request, for each server.
  final Map<String, List<String>> tokens = {'api': [], 'interceptor': [], 'plain': []};

  /// The address of your server.
  Uri get api => Uri.parse('https://127.0.0.1:${_api.port}/');

  /// The address of the person in the middle.
  Uri get interceptor => Uri.parse('https://127.0.0.1:${_interceptor.port}/');

  /// The address of the server without TLS.
  Uri get plain => Uri.parse('http://127.0.0.1:${_plain.port}/');

  void _serve(HttpServer server, String name) {
    server.listen((request) {
      tokens[name]!.add(request.headers.value('Authorization') ?? '');
      final response = request.response;
      if (request.uri.path == '/old') {
        // A redirect from https to http.
        response
          ..statusCode = HttpStatus.found
          ..headers.set('Location', plain.resolve('new').toString());
      } else {
        response.write('hello from $name');
      }
      unawaited(response.close());
    });
  }

  /// Stops the servers.
  Future<void> close() async {
    await _api.close(force: true);
    await _interceptor.close(force: true);
    await _plain.close(force: true);
  }
}
