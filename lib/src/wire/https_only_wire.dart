import 'dart:async';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that sends only requests that use `https`.
///
/// For a request with a different scheme, for example `http`, the wire
/// gives an [InsecureRequestFailure] and sends nothing. Without TLS, a
/// person in the middle of the connection can read and change the request,
/// its credentials, and the response. The wire also stops a base address
/// that has `http` by mistake.
///
/// Add this wire first, so that it wraps the transport. Then it checks each
/// request that the transport sends, also each redirect of
/// `AutoRedirectingWire` and each attempt of `RetryWire`. A credential that
/// a wire after it adds, for example the token of `TokenAuthWire`, does not
/// go out without TLS.
///
/// The wire cannot see a redirect that the client of the transport follows
/// by itself. Such a redirect can go from `https` to `http`. Thus inside
/// this wire, `HttpWire` and `DioWire` with `followRedirects: true` give an
/// [InvalidRequestFailure] and send nothing (see [isActive]). Use
/// `AutoRedirectingWire` to follow redirects.
///
/// ```dart
/// final api = Api(base: home, wire: const HttpWire())
///     .through(HttpsOnlyWire.decorator())
///     .through(AutoRedirectingWire.decorator())
///     .through(TokenAuthWire.decorator(token: tokens.token));
/// ```
///
/// Set [allowLoopback] to also send `http` requests to this computer, for
/// example to a development server. The wire then accepts the host
/// `localhost`, an IPv4 address from `127.0.0.0` to `127.255.255.255`, and
/// the IPv6 address `::1`. It does not accept a different name, for example
/// `api.localhost`, because the resolver of the system can give an address
/// on the network for it.
///
/// The wire checks only the address. The transport checks the certificate
/// of the server. To trust only the certificates of your server, add a
/// `PinnedWire` from `io.dart`.
final class HttpsOnlyWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] only the requests that use
  /// `https`.
  const HttpsOnlyWire(this.origin, {this.allowLoopback = false});

  /// Returns a [WireDecorator] that makes an [HttpsOnlyWire] with these
  /// options.
  ///
  /// ```dart
  /// request.through(HttpsOnlyWire.decorator(allowLoopback: true));
  /// ```
  static WireDecorator decorator({bool allowLoopback = false}) =>
      (origin) => HttpsOnlyWire(origin, allowLoopback: allowLoopback);

  /// The wire that receives each request that uses `https`.
  final Wire origin;

  /// Whether the wire also sends an `http` request to this computer.
  final bool allowLoopback;

  /// Whether the current code runs inside an [HttpsOnlyWire] or a
  /// `PinnedWire`.
  ///
  /// A transport that can follow redirects by itself reads this value. These
  /// wires cannot check such a redirect. Thus the transport must not follow
  /// it. `HttpWire` and `DioWire` with `followRedirects: true` give an
  /// [InvalidRequestFailure] if this value is `true`.
  static bool get isActive => Zone.current[_zoneKey] == true;

  @override
  String get name => 'HttpsOnlyWire';

  @override
  Future<Result<Response>> send(Request request) async =>
      _permits(request.uri) ? runHttpsOnly(() => origin.send(request)) : const Err(InsecureRequestFailure());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async =>
      _permits(request.uri) ? runHttpsOnly(() => origin.streamOrSend(request)) : const Err(InsecureRequestFailure());

  bool _permits(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') return true;
    return allowLoopback && scheme == 'http' && _isLoopback(uri.host);
  }

  /// Whether [host] is `localhost` or a loopback IP address.
  static bool _isLoopback(String host) {
    final name = host.toLowerCase();
    if (name == 'localhost') return true;
    try {
      return Uri.parseIPv4Address(name).first == 127;
    } on FormatException {
      // The host is not an IPv4 address.
    }
    try {
      final bytes = Uri.parseIPv6Address(name);
      final prefix = bytes.sublist(0, 10).every((byte) => byte == 0);
      // `::1`, or an IPv4 loopback address in IPv6 form (`::ffff:127.0.0.1`).
      final loopback = bytes.sublist(10, 15).every((byte) => byte == 0) && bytes[15] == 1;
      final mapped = bytes[10] == 0xff && bytes[11] == 0xff && bytes[12] == 127;
      return prefix && (loopback || mapped);
    } on FormatException {
      return false;
    }
  }
}

/// The key of the zone value that [HttpsOnlyWire.isActive] reads.
final Object _zoneKey = Object();

/// Runs [body] in a zone where [HttpsOnlyWire.isActive] is `true`.
///
/// `PinnedWire` also calls it. The public libraries do not export this
/// function.
R runHttpsOnly<R>(R Function() body) => runZoned(body, zoneValues: {_zoneKey: true});
