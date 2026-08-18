import 'dart:convert';

import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/wire.dart';

/// A [Wire] that adds HTTP basic authentication to each request.
///
/// The wire reads the user name and the password from the user information
/// of the URI, for example `http://jeff:secret@example.com`. A URI with no
/// password, for example `http://token@example.com`, gives an empty
/// password. The credentials always have a `:` after the user name, as RFC
/// 7617 specifies. The wire does not change a request that has no user
/// information or that already has an `Authorization` header.
final class BasicAuthWire implements StreamWire {
  /// Creates a wire that sends through [origin].
  const BasicAuthWire(this.origin);

  /// The wire that receives the changed request.
  final Wire origin;

  @override
  Future<Result<Response>> send(Request request) => origin.send(_prepare(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) => origin.streamOrSend(_prepare(request));

  Request _prepare(Request request) {
    final info = request.uri.userInfo;
    if (info.isEmpty || request.headers.contains('Authorization')) return request;
    // The first `:` divides the user name from the password. A password
    // can contain more colons.
    final colon = info.indexOf(':');
    final user = colon < 0 ? info : info.substring(0, colon);
    final password = colon < 0 ? '' : info.substring(colon + 1);
    final credentials = '${_decode(user)}:${_decode(password)}';
    return request.copyWith(
      headers: request.headers.add('Authorization', 'Basic ${base64.encode(utf8.encode(credentials))}'),
    );
  }

  static String _decode(String text) {
    try {
      return Uri.decodeComponent(text);
    } on Object {
      return text;
    }
  }
}
