import 'dart:convert';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that adds HTTP basic authentication to each request.
///
/// The wire reads the user name and the password from the user information
/// of the URI, for example `http://jeff:secret@example.com`. A URI with no
/// password, for example `http://token@example.com`, gives an empty
/// password. The credentials always have a `:` after the user name, as RFC
/// 7617 specifies. The wire does not change a request that has no user
/// information or that already has an `Authorization` header.
///
/// The first `:` of the user information divides the user name from the
/// password. Thus a password can contain a `:`, but a user name cannot. RFC
/// 7617 also does not let a user name contain a `:`. The wire decodes an
/// encoded colon in the user name, for example `corp%3Ajeff`, to a `:`.
/// Then the server reads a different user name and password. Thus the wire
/// gives an [InvalidRequestFailure] for such a user name, and sends nothing.
final class BasicAuthWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin].
  const BasicAuthWire(this.origin);

  /// The wire that receives the changed request.
  final Wire origin;

  @override
  String get name => 'BasicAuthWire';

  @override
  Future<Result<Response>> send(Request request) async => switch (_prepare(request)) {
    Ok(:final value) => origin.send(value),
    Err(:final failure) => Err(failure),
  };

  @override
  Future<Result<StreamedResponse>> stream(Request request) async => switch (_prepare(request)) {
    Ok(:final value) => origin.streamOrSend(value),
    Err(:final failure) => Err(failure),
  };

  /// Returns [request] with the `Authorization` header, or an
  /// [InvalidRequestFailure] if the decoded user name contains a `:`.
  Result<Request> _prepare(Request request) {
    final info = request.uri.userInfo;
    if (info.isEmpty || request.headers.contains('Authorization')) return Ok(request);
    // The first `:` divides the user name from the password. A password
    // can contain more colons.
    final colon = info.indexOf(':');
    final user = colon < 0 ? info : info.substring(0, colon);
    final password = colon < 0 ? '' : info.substring(colon + 1);
    final name = _decode(user);
    if (name.contains(':')) return const Err(_colonInName);
    final credentials = '$name:${_decode(password)}';
    return Ok(
      request.copyWith(
        headers: request.headers.add('Authorization', 'Basic ${base64.encode(utf8.encode(credentials))}'),
      ),
    );
  }

  static const InvalidRequestFailure _colonInName = InvalidRequestFailure(
    'The user name of the URI contains a colon. Basic authentication cannot send it, because the server reads '
    'the text after the colon as the password.',
  );

  static String _decode(String text) {
    try {
      return Uri.decodeComponent(text);
    } on Object {
      return text;
    }
  }
}
