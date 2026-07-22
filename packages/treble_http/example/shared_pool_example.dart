import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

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

/// Compares a client for each request with a shared pool of connections.
Future<void> main() async {
  final server = await CountingServer.start();
  final home = server.home;

  // 1. HttpWire with no client creates a client, and a connection, for each
  //    request.
  for (var i = 0; i < 5; i++) {
    await Request(uri: home.appendPath('item'), wire: const HttpWire()).fetch();
  }
  print('A client for each request: ${server.ports.length} connections for 5 requests');

  // 2. A shared pooled client keeps the connection open between requests.
  server.ports.clear();
  final pool = SharedClient(create: () => pooledClient(maxConnectionsPerHost: 2));
  final pooled = Request(uri: home, wire: HttpWire(client: pool.client));
  for (var i = 0; i < 5; i++) {
    await pooled.copyWith(uri: home.appendPath('item')).fetch();
  }
  print('A shared pool, in sequence: ${server.ports.length} connection for 5 requests');

  // 3. The pool limits the parallel connections to each host. Other requests
  //    wait for a free connection.
  server.ports.clear();
  await Future.wait([for (var i = 0; i < 6; i++) pooled.copyWith(uri: home.appendPath('slow')).fetch()]);
  print('A shared pool, in parallel: ${server.ports.length} connections for 6 requests (maximum 2)');
  await pool.close();

  await server.stop();
}
