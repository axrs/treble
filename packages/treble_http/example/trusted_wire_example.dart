import 'dart:async';
import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

/// Sends a request to a local HTTPS server that has a self-signed
/// certificate, first without and then with a [TrustedWire].
///
/// Use [TrustedWire] only for tests. It removes the protection of HTTPS.
Future<void> main() async {
  String fixture(String name) =>
      Platform.script.resolve('../../../test/fixtures/$name').toFilePath();
  final context = SecurityContext()
    ..useCertificateChain(fixture('cert.pem'))
    ..usePrivateKey(fixture('key.pem'));
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    context,
  );
  server.listen((request) {
    request.response.write('secret');
    unawaited(request.response.close());
  });
  final home = Uri.parse('https://127.0.0.1:${server.port}/');

  // The default wire refuses the certificate.
  final refused = await Request(uri: home, wire: const HttpWire()).fetch();
  print('Without TrustedWire: ${refused.failureOrNull}');

  // TrustedWire accepts the certificate. It has an effect only on a client
  // that the origin creates while it sends, such as the default HttpWire().
  final trusted = await Request(uri: home, wire: const HttpWire()).through(TrustedWire.new).fetch();
  print('With TrustedWire: ${trusted.valueOrNull?.text.valueOrNull}');

  // A shared client was created before, thus TrustedWire has no effect on
  // it. Give such a client its own certificate callback.
  final inner = HttpClient()..badCertificateCallback = (_, _, _) => true;
  final shared = SharedClient(create: () => abortableIoClient(inner));
  final pooled = await Request(
    uri: home,
    wire: HttpWire(client: shared.client),
  ).fetch();
  print('With a shared client: ${pooled.valueOrNull?.text.valueOrNull}');

  await shared.close();
  await server.close(force: true);
}
