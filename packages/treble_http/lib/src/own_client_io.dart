import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:treble/io.dart' show PinnedWire;

import 'abortable_client.dart';
import 'pooled_client.dart';

/// Returns a client for one request of `HttpWire`.
///
/// If [connect] is not `null`, a connection attempt of the client fails
/// after [connect]. The function uses the default client of the zone (see
/// `http.runWithClient`) if that client is not an `IOClient`. Then
/// [connect] does not apply.
///
/// Inside a [PinnedWire], the function always creates a new `dart:io`
/// client. Only such a client gets the pins. A client of the zone can be a
/// client that does not use `dart:io`, for example a `CupertinoClient`. It
/// can also be a client that exists before the request.
AbortableClient ownClient(Duration? connect) {
  if (PinnedWire.isActive) return abortableIoClient(HttpClient()..connectionTimeout = connect);
  if (connect == null) return AbortableClient();
  final fallback = http.Client();
  if (fallback is! IOClient) return trustAbortable(fallback);
  fallback.close();
  return abortableIoClient(HttpClient()..connectionTimeout = connect);
}
