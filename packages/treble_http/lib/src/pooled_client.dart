import 'dart:io';

import 'package:http/io_client.dart';

import 'abortable_client.dart';

/// Creates a client that keeps a pool of connections for each host.
///
/// The pool has a maximum of [maxConnectionsPerHost] connections for each
/// host. The pool closes a connection that it does not use for
/// [idleTimeout].
/// A connection attempt fails after [connectTimeout].
AbortableClient pooledClient({
  int maxConnectionsPerHost = 6,
  Duration? idleTimeout,
  Duration? connectTimeout,
}) {
  final inner = HttpClient()
    ..maxConnectionsPerHost = maxConnectionsPerHost
    ..connectionTimeout = connectTimeout;
  if (idleTimeout != null) inner.idleTimeout = idleTimeout;
  return abortableIoClient(inner);
}

/// Creates a client that sends requests with [client].
///
/// Use it to set more options of the `dart:io` client than [pooledClient]
/// sets. Examples are a certificate callback and a proxy.
///
/// ```dart
/// final client = abortableIoClient(HttpClient()..findProxy = (_) => 'PROXY host:8080');
/// ```
AbortableClient abortableIoClient(HttpClient client) => trustAbortable(IOClient(client));
