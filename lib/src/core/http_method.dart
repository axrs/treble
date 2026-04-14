/// The method of an HTTP request, for example `GET`.
///
/// Use the constants for the standard methods. Use [HttpMethod.new] for a
/// method that is not standard.
extension type const HttpMethod(String value) implements Object {
  /// The `GET` method.
  static const HttpMethod get = HttpMethod('GET');

  /// The `POST` method.
  static const HttpMethod post = HttpMethod('POST');

  /// The `PUT` method.
  static const HttpMethod put = HttpMethod('PUT');

  /// The `HEAD` method.
  static const HttpMethod head = HttpMethod('HEAD');

  /// The `DELETE` method.
  static const HttpMethod delete = HttpMethod('DELETE');

  /// The `OPTIONS` method.
  static const HttpMethod options = HttpMethod('OPTIONS');

  /// The `PATCH` method.
  static const HttpMethod patch = HttpMethod('PATCH');
}
