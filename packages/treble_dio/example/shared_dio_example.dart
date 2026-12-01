import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:treble_dio/treble_dio.dart';

/// A local server that counts the TCP connections that clients open.
///
/// Each connection has a different client port. Thus the number of ports is
/// the number of connections.
final class CountingServer {
  CountingServer._(this._server) {
    _server.listen((request) async {
      final port = request.connectionInfo?.remotePort;
      if (port != null) ports.add(port);
      if (request.uri.path == '/slow') {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      request.response.write('ok');
      await request.response.close();
    });
  }

  /// Starts a server on a free port.
  static Future<CountingServer> start() async =>
      CountingServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;

  /// The client ports of all connections.
  final Set<int> ports = {};

  /// The address of the server.
  Uri get home => Uri.parse('http://127.0.0.1:${_server.port}');

  /// Stops the server.
  Future<void> stop() => _server.close(force: true);
}

/// Creates a Dio client that keeps a pool of connections for each host.
///
/// The adapter creates one `HttpClient`. The client keeps a maximum of
/// [maxConnectionsPerHost] connections for each host. It closes a
/// connection that it does not use for [idleTimeout].
Dio pooledDio({int maxConnectionsPerHost = 4, Duration idleTimeout = const Duration(seconds: 30)}) =>
    Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          persistentConnection: true,
        ),
      )
      ..httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient()
          ..maxConnectionsPerHost = maxConnectionsPerHost
          ..idleTimeout = idleTimeout,
      );

/// Compares a Dio client for each request with one shared Dio client.
Future<void> main() async {
  final server = await CountingServer.start();
  final home = server.home;

  // 1. DioWire with no client creates a client, and a connection, for each
  //    request.
  for (var i = 0; i < 5; i++) {
    await Request(uri: home.appendPath('item'), wire: const DioWire()).fetch();
  }
  print('A client for each request: ${server.ports.length} connections for 5 requests');

  // 2. One shared Dio client keeps the connection open between requests.
  server.ports.clear();
  final client = pooledDio(maxConnectionsPerHost: 2);
  final base = Request(
    uri: home,
    wire: DioWire(client: client),
  ).through(RetryWire.decorator(attempts: 2));
  for (var i = 0; i < 5; i++) {
    await base.copyWith(uri: home.appendPath('item')).fetch();
  }
  print('A shared client, in sequence: ${server.ports.length} connection for 5 requests');

  // 3. The pool limits the parallel connections to each host.
  server.ports.clear();
  final results = await Future.wait([
    for (var i = 0; i < 6; i++) base.copyWith(uri: home.appendPath('slow')).fetch(),
  ]);
  final ok = results.where((r) => r.isOk).length;
  print('A shared client, in parallel: ${server.ports.length} connections for $ok requests (maximum 2)');

  // 4. Close the shared client when the app stops.
  client.close();
  await server.stop();
}
