import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that puts all cookies of a request into one `Cookie` header.
///
/// If a cookie name occurs more than one time, the wire keeps the last
/// value. The wire removes a cookie that has an empty value, for example
/// `a=`. It keeps a cookie that has only a name, for example `flag`.
final class CookieOptimizingWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin].
  const CookieOptimizingWire(this.origin);

  /// The wire that receives the changed request.
  final Wire origin;

  @override
  String get name => 'CookieOptimizingWire';

  @override
  Future<Result<Response>> send(Request request) => origin.send(_prepare(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) => origin.streamOrSend(_prepare(request));

  Request _prepare(Request request) {
    // A value of `null` is a cookie that has only a name.
    final cookies = <String, String?>{};
    for (final header in request.headers.values('Cookie')) {
      for (final cookie in header.split(';')) {
        final index = cookie.indexOf('=');
        final name = (index < 0 ? cookie : cookie.substring(0, index)).trim();
        if (name.isEmpty) continue;
        final value = index < 0 ? null : cookie.substring(index + 1).trim();
        cookies.remove(name);
        if (value == null || value.isNotEmpty) cookies[name] = value;
      }
    }
    var headers = request.headers.reset('Cookie');
    if (cookies.isNotEmpty) {
      headers = headers.add(
        'Cookie',
        cookies.entries.map((c) => c.value == null ? c.key : '${c.key}=${c.value}').join('; '),
      );
    }
    return request.copyWith(headers: headers);
  }
}
