import 'dart:async';
import 'dart:io';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import 'pinned_wire.dart';

/// A [Wire] that accepts each TLS certificate, also one that is not valid.
///
/// Use this wire only for tests. It removes the protection of HTTPS.
///
/// The wire has an effect only on a `dart:io` `HttpClient` that a client
/// creates while the wire sends the request. For example, `HttpWire()` and
/// `DioWire()` with no client create a new client for each request.
///
/// Do not use this wire with a client that you share with other requests.
/// A shared client can create its `HttpClient` during the first request,
/// and then keep it. For example, a shared `Dio` client does this. Then the
/// shared client accepts each certificate for all later requests, also for
/// requests without this wire. This wire does not change an `HttpWire` with
/// a client that you supply, because its `HttpClient` exists before the
/// request.
///
/// The wires inside this wire also run in its zone. Thus a wire inside it
/// that sends its own request also accepts each certificate. An example is a
/// token function that sends a login request. A `TokenCache` runs its fetch
/// in its own zone, and is safe. Give this wire to the transport only, as
/// the base wire, for example `wire: TrustedWire(const HttpWire())`.
///
/// Inside a `PinnedWire`, this wire gives an [InvalidRequestFailure] and
/// sends nothing. It would accept each certificate, also one that the pins
/// do not trust, and thus remove the pins. A `TrustedWire` that wraps a
/// `PinnedWire` does not change the pins (see `PinnedWire`).
final class TrustedWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin].
  const TrustedWire(this.origin);

  /// The wire that receives the request.
  final Wire origin;

  @override
  String get name => 'TrustedWire';

  @override
  Future<Result<Response>> send(Request request) =>
      PinnedWire.isActive ? Future.value(const Err(_insidePins)) : _trusted(() => origin.send(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) =>
      PinnedWire.isActive ? Future.value(const Err(_insidePins)) : _trusted(() => origin.streamOrSend(request));

  static const InvalidRequestFailure _insidePins = InvalidRequestFailure(
    'A TrustedWire inside a PinnedWire would accept each certificate and remove the pins. '
    'Remove the TrustedWire, or add it after the PinnedWire, so that it wraps the PinnedWire.',
  );

  Future<T> _trusted<T>(Future<T> Function() body) {
    final parent = Zone.current;
    return HttpOverrides.runZoned(
      body,
      createHttpClient: (context) =>
          parent.run(() => HttpClient(context: context))..badCertificateCallback = (_, _, _) => true,
    );
  }
}
