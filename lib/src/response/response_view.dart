import '../core/headers.dart';
import '../core/response.dart';
import '../core/result.dart';

/// A [Response] that reads all its data from an [origin] response.
///
/// A subclass adds methods that check or decode the data.
abstract base class ResponseView implements Response {
  /// Creates a view of [origin].
  const ResponseView(this.origin);

  /// The response that supplies the data.
  final Response origin;

  @override
  int get status => origin.status;

  @override
  String get reason => origin.reason;

  @override
  Headers get headers => origin.headers;

  @override
  List<int> get bytes => origin.bytes;

  @override
  Result<String> get text => origin.text;

  @override
  String toString() => origin.toString();
}
