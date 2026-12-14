import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';
import '../wire/https_only_wire.dart';

/// A [Wire] that trusts only the certificates that you pin.
///
/// The transport accepts a server only if its certificate chain contains one
/// of the pinned certificates. Thus the wire stops a person in the middle of
/// the connection, also one with a certificate that the device trusts. An
/// example is a certificate from a different certificate authority. Another
/// example is a certificate from a root certificate that a user or a company
/// added to the device. Pin one of these:
///
/// - The certificate of the server. You must change the pin when the
///   server gets a new certificate.
/// - The certificate of the authority that signed the server certificate,
///   for example the intermediate or the root certificate of the chain.
///   Then the pin stays correct when the server gets a new certificate from
///   the same authority.
///
/// Pin more than one certificate, for example the next certificate of the
/// server. Then a change of the server certificate does not stop your app.
///
/// ```dart
/// final api = Api(base: home, wire: const HttpWire())
///     .through(PinnedWire.decorator(certificates: [File('ca.pem').readAsBytesSync()]));
/// ```
///
/// Each item of `certificates` is the bytes of a PEM file, which can contain
/// more than one certificate. A list with no item, or data that is not a
/// certificate, gives an [InvalidRequestFailure], and the wire sends
/// nothing. To add a client certificate for mutual TLS, give a `configure`
/// function. It receives the `SecurityContext` of the pins.
///
/// The TLS handshake checks the pins before the client sends the request.
/// Thus a server that the pins do not trust gets no part of the request. The
/// result is a [ConnectionFailure], the same as for a certificate that is
/// not valid.
///
/// For a request that does not use `https`, the wire gives an
/// [InsecureRequestFailure] and sends nothing, because a pin has no effect
/// without TLS. The wire also sets [HttpsOnlyWire.isActive]. The wire cannot
/// check a redirect that a transport follows by itself. Thus such a
/// transport refuses to send.
///
/// ## The clients that the wire protects
///
/// The wire has an effect only on a `dart:io` `HttpClient` that a client
/// creates while the wire sends the request. For example, `HttpWire()` and
/// `DioWire()` with no client create a new client for each request. Inside
/// this wire, `HttpWire()` always uses a `dart:io` client (see [isActive]).
/// This is also true if `http.runWithClient` selects a different client for
/// the zone, for example a `CupertinoClient`.
///
/// The wire creates each such `HttpClient` itself, with a `SecurityContext`
/// that has only the pins. Thus a different `HttpOverrides`, for example an
/// `HttpOverrides.global` of the app or a `TrustedWire` that wraps this
/// wire, does not change it. If code inside the wire creates an `HttpClient`
/// with a `SecurityContext` of its own, the wire cannot keep that context
/// and the pins. Then the request gives an [InvalidRequestFailure] and sends
/// nothing. Use `configure` in place of that context.
///
/// The wire does not protect a client that exists before the request, for
/// example an `HttpWire` with a client that you supply. A shared `Dio`
/// client creates its `HttpClient` in its first request and keeps it for all
/// later requests. Thus the pins of that request stay, and a later wire has
/// no effect. Give such a client the client of [httpClient]:
///
/// ```dart
/// // httpClient gives a failure only for certificates that are not valid.
/// final shared = SharedClient(
///   create: () => abortableIoClient(PinnedWire.httpClient(certificates: [pem]).valueOrNull!),
/// );
/// ```
///
/// ## The zone of the wire
///
/// The wires inside this wire also run in its zone. Thus the pins apply to
/// each redirect of an `AutoRedirectingWire` inside it, and a redirect to a
/// server that the pins do not trust fails. A `TrustedWire` inside this
/// wire would accept each certificate. Thus it gives an
/// [InvalidRequestFailure] and sends nothing.
///
/// The pins do not apply to code that runs in a different zone. A
/// `TokenCache` runs its fetch in the zone where you created the cache. A
/// token function of a `TokenAuthWire` that wraps this wire runs outside the
/// zone. The login request of such a function has no pins, and it often has
/// a password. Give the login request its own `PinnedWire`.
///
/// The wire needs `dart:io`. A browser does not let an app pin a
/// certificate.
final class PinnedWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] and trusts only
  /// [certificates].
  ///
  /// The wire keeps a copy of [certificates] that cannot change. The
  /// [configure] function can add more to the `SecurityContext`, for example
  /// a client certificate.
  PinnedWire(
    Wire origin, {
    required Iterable<List<int>> certificates,
    void Function(SecurityContext context)? configure,
  }) : this._(origin, _Pins(certificates, configure));

  PinnedWire._(this.origin, this._pins);

  /// Returns a [WireDecorator] that makes a [PinnedWire] that trusts only
  /// [certificates].
  ///
  /// Each wire from the decorator shares one `SecurityContext`. Thus the
  /// wire reads the certificates, and calls [configure], one time only.
  static WireDecorator decorator({
    required Iterable<List<int>> certificates,
    void Function(SecurityContext context)? configure,
  }) {
    final pins = _Pins(certificates, configure);
    return (origin) => PinnedWire._(origin, pins);
  }

  /// Creates a `dart:io` `HttpClient` that trusts only [certificates].
  ///
  /// Use it for a client that exists before the request, for example a
  /// shared client. The function creates the client itself, as the wire
  /// does. Thus an `HttpOverrides`, for example `HttpOverrides.global`, does
  /// not change it. Do not set a `badCertificateCallback` on the client. It
  /// can accept a certificate that the pins do not trust.
  ///
  /// The [configure] function can add more to the `SecurityContext`, for
  /// example a client certificate. Returns an [InvalidRequestFailure] if
  /// [certificates] is empty, has data that is not a certificate, or if
  /// [configure] throws.
  static Result<HttpClient> httpClient({
    required Iterable<List<int>> certificates,
    void Function(SecurityContext context)? configure,
  }) => _Pins(certificates, configure).context.map(_plain.createHttpClient);

  /// Whether the current code runs inside a [PinnedWire].
  ///
  /// A transport that can select a client that does not use `dart:io` reads
  /// this value. Only a `dart:io` `HttpClient` gets the pins. For example,
  /// `HttpWire()` then uses a `dart:io` client in place of the client of
  /// `http.runWithClient`.
  static bool get isActive => Zone.current[_zoneKey] == true;

  /// The wire that receives the request.
  final Wire origin;

  final _Pins _pins;

  @override
  String get name => 'PinnedWire';

  @override
  Future<Result<Response>> send(Request request) => _pinned(request, () => origin.send(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) => _pinned(request, () => origin.streamOrSend(request));

  Future<Result<T>> _pinned<T>(Request request, Future<Result<T>> Function() body) async {
    if (request.uri.scheme.toLowerCase() != 'https') return const Err(InsecureRequestFailure());
    final SecurityContext context;
    switch (_pins.context) {
      case Err(:final failure):
        return Err(failure);
      case Ok(:final value):
        context = value;
    }
    // Code inside the wire asked for a SecurityContext of its own.
    var refused = false;
    HttpClient create(SecurityContext? requested) {
      if (requested != null) {
        refused = true;
        throw StateError(_foreignContext.message);
      }
      // The default overrides create a plain `HttpClient`. They do not call
      // the overrides of a parent zone, which can accept each certificate.
      return _plain.createHttpClient(context);
    }

    try {
      final result = await runHttpsOnly(
        () => runZoned(
          () => HttpOverrides.runZoned(body, createHttpClient: create),
          zoneValues: {_zoneKey: true},
        ),
      );
      return refused && result.isErr ? const Err(_foreignContext) : result;
    } on Object {
      if (refused) return const Err(_foreignContext);
      rethrow;
    }
  }

  static final HttpOverrides _plain = _PlainOverrides();

  /// The key of the zone value that [isActive] reads.
  static final Object _zoneKey = Object();

  static const InvalidRequestFailure _foreignContext = InvalidRequestFailure(
    'An HttpClient inside PinnedWire has a SecurityContext of its own. The wire cannot keep it and the pins. '
    'Give PinnedWire a configure function in place of that context.',
  );
}

/// The overrides that create an `HttpClient` with no change.
final class _PlainOverrides extends HttpOverrides {}

/// The pinned certificates, and the `SecurityContext` that trusts only them.
final class _Pins {
  _Pins(Iterable<List<int>> certificates, this._configure)
    : _certificates = List.unmodifiable([for (final bytes in certificates) Uint8List.fromList(bytes)]);

  final List<Uint8List> _certificates;

  final void Function(SecurityContext context)? _configure;

  /// The context, or a failure if a certificate is not valid.
  late final Result<SecurityContext> context = _create();

  Result<SecurityContext> _create() {
    if (_certificates.isEmpty) {
      return const Err(InvalidRequestFailure('The wire has no pinned certificates.'));
    }
    final context = SecurityContext(withTrustedRoots: false);
    try {
      for (final bytes in _certificates) {
        context.setTrustedCertificatesBytes(bytes);
      }
    } on Object catch (error) {
      return Err(InvalidRequestFailure('A pinned certificate is not valid.', cause: error));
    }
    try {
      _configure?.call(context);
    } on Object catch (error) {
      return Err(InvalidRequestFailure('The configure function of the pins failed.', cause: error));
    }
    return Ok(context);
  }
}
