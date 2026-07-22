import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'abortable_client.dart';
import 'pooled_client.dart';

/// Returns a client for one request of `HttpWire`.
///
/// If [connect] is not `null`, a connection attempt of the client fails
/// after [connect]. The function uses the default client of the zone (see
/// `http.runWithClient`) if that client is not an `IOClient`. Then
/// [connect] does not apply.
AbortableClient ownClient(Duration? connect) {
  if (connect == null) return AbortableClient();
  final fallback = http.Client();
  if (fallback is! IOClient) return trustAbortable(fallback);
  fallback.close();
  return abortableIoClient(HttpClient()..connectionTimeout = connect);
}
