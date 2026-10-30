import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:http/retry.dart';

/// A `package:http` client that stops its network activity when the caller
/// aborts a request.
///
/// Only known clients can become an [AbortableClient]. Each of these clients
/// obeys [http.Abortable]:
///
/// - [AbortableClient.new] uses the default client of the platform. This is
///   an `IOClient` on the Dart VM and Flutter, and a `BrowserClient` on the
///   web.
/// - [AbortableClient.retry] wraps a different [AbortableClient] in a
///   `RetryClient`.
/// - `pooledClient` and `abortableIoClient` in `package:treble_http/io.dart`
///   make an `IOClient` from a `dart:io` `HttpClient`.
///
/// Thus a cancel token or a time limit always stops the request of an
/// `HttpWire` that uses this client. To use a client that is not in this
/// list, use `HttpWire.unchecked`.
final class AbortableClient extends http.BaseClient {
  AbortableClient._(this._inner);

  /// Creates a client that uses the default client of the platform.
  factory AbortableClient() => AbortableClient._(http.Client());

  /// Creates a client that sends a request again through [inner].
  ///
  /// The client sends again a maximum of [retries] times. By default, it
  /// sends again after a status of 503. Set [when] to change the rule for a
  /// response, and [whenError] to send again after an error. The [delay]
  /// function gives the wait time before each new attempt. The client calls
  /// [onRetry] before each new attempt.
  ///
  /// The client does not send again a request after an abort.
  ///
  /// `HttpWire` does not see the attempts of this client. Thus
  /// `Timeouts.socket` and `Timeouts.request` include all attempts and the
  /// waits between them, also if the server replies at once each time. To
  /// give each attempt its own limits, use a `RetryWire` in place of this
  /// client.
  factory AbortableClient.retry(
    AbortableClient inner, {
    int retries = 3,
    FutureOr<bool> Function(http.BaseResponse response)? when,
    FutureOr<bool> Function(Object error, StackTrace stack)? whenError,
    Duration Function(int retryCount)? delay,
    FutureOr<void> Function(http.BaseRequest request, http.BaseResponse? response, int retryCount)? onRetry,
  }) => AbortableClient._(
    RetryClient(
      inner,
      retries: retries,
      when: when ?? (response) => response.statusCode == 503,
      whenError: whenError ?? (_, _) => false,
      delay: delay ?? (count) => const Duration(milliseconds: 500) * pow(1.5, count),
      onRetry: onRetry,
    ),
  );

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _inner.send(request);

  @override
  void close() => _inner.close();
}

/// Makes an [AbortableClient] from [client], a client that obeys
/// [http.Abortable].
///
/// The public libraries of this package do not export this function. Only
/// the code of this package can call it, for a client that it knows.
AbortableClient trustAbortable(http.Client client) => AbortableClient._(client);
