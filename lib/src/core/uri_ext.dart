/// Helpers that make a changed copy of a [Uri].
extension RequestUri on Uri {
  /// Returns a copy that has one more query parameter [name] with [value].
  Uri queryParam(String name, Object value) => queryParams({name: value});

  /// Returns a copy that has the query parameters [values] added.
  ///
  /// If a value is an [Iterable], each element becomes one parameter value.
  /// The new parameters go after the current query. The current query keeps
  /// its text with no change. Thus the method does not change a signed URI,
  /// for example a presigned download link.
  Uri queryParams(Map<String, Object> values) {
    final added = Uri(
      queryParameters: {
        for (final MapEntry(:key, :value) in values.entries)
          key: value is Iterable<Object?> ? [for (final item in value) '$item'] : ['$value'],
      },
    ).query;
    if (added.isEmpty) return this;
    return replace(query: query.isEmpty ? added : '$query&$added');
  }

  /// Returns a copy that has [segment] added to the end of the path.
  ///
  /// The [segment] can contain more than one segment, divided by `/`. A
  /// segment can be percent-encoded, for example `a%2Fb`. This method does
  /// not encode it two times, and does not decode it. Thus `%3B` stays
  /// `%3B`, and does not become a `;` that a server reads as a different
  /// character. The method also encodes each character that a path cannot
  /// contain. Examples are a space, a `\`, and a `%` with no two hexadecimal
  /// digits after it. If [segment] ends with `/`, the path also ends with
  /// `/`.
  ///
  /// The result always starts with the path of this URI, with its text
  /// unchanged, for example `%2B` stays `%2B`. A `.` segment has
  /// no effect. A `..` segment removes the previous segment of [segment],
  /// but never a segment of this URI. This is also true for an encoded dot,
  /// for example `%2E%2E`. Thus text from a user cannot move the request
  /// out of the path of this URI.
  ///
  /// A segment with an encoded slash, for example `a%2Fb`, stays one
  /// segment. Some servers decode `%2F` and `%5C`. Thus the method also
  /// removes each `.` and `..` between encoded slashes or backslashes. For
  /// example, `..%2F..%2Fadmin` becomes `admin`.
  ///
  /// Some servers, for example Tomcat, remove a path parameter, the text
  /// after `;`, before they read a dot segment. Thus `..;x` and `.;x` are
  /// dot segments for this method, the same as `..` and `.`.
  ///
  /// ```dart
  /// Uri.parse('https://example.com/v1/users').appendPath('../admin');
  /// // https://example.com/v1/users/admin
  /// ```
  Uri appendPath(String segment) {
    final added = <String>[];
    for (final raw in segment.split('/')) {
      if (raw.isEmpty) continue;
      // Find the dot segments from the decoded text, also `%2E%2E`.
      final name = _dotName(raw);
      if (name == '.') continue;
      if (name == '..') {
        if (added.isNotEmpty) added.removeLast();
        continue;
      }
      final part = _withoutDots(raw);
      if (part.isNotEmpty) added.add(_encode(part));
    }
    final slash = segment.endsWith('/');
    if (added.isEmpty) {
      return slash && path.isNotEmpty && !path.endsWith('/') ? replace(path: '$path/') : this;
    }
    // Keep the text of the current path. Thus a signed path, or a path with
    // an encoded character such as `%2B`, does not change.
    final current = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    return replace(path: '$current/${added.join('/')}${slash ? '/' : ''}');
  }

  /// Removes each `.` and `..` piece between the encoded slashes and the
  /// backslashes of one [raw] segment. The pieces that stay are joined with
  /// `%2F`. A [raw] segment with no such piece does not change.
  static String _withoutDots(String raw) {
    final pieces = raw.split(_separator);
    if (pieces.length < 2 || !pieces.any(_isDots)) return raw;
    return pieces.where((piece) => piece.isNotEmpty && !_isDots(piece)).join('%2F');
  }

  /// Whether the [piece] of a segment is `.` or `..`, also when encoded or
  /// with a path parameter.
  static bool _isDots(String piece) {
    final name = _dotName(piece);
    return name == '.' || name == '..';
  }

  /// Returns the decoded [raw] segment with no path parameter, the text
  /// after the first `;`. A server that removes the parameter reads `..;x`
  /// as `..`.
  static String _dotName(String raw) {
    final name = _decode(raw);
    final semicolon = name.indexOf(';');
    return semicolon < 0 ? name : name.substring(0, semicolon);
  }

  /// An encoded slash or backslash, or a backslash. Some servers read each
  /// of them as a slash.
  static final RegExp _separator = RegExp(r'%2[Ff]|%5[Cc]|\\');

  /// Returns [part] with each percent-encoded character as it is, and each
  /// other character that a path segment cannot contain encoded.
  ///
  /// A text of `.` or `..` between two escapes, for example in `a%20.%20b`,
  /// is not a dot segment. `Uri` removes a dot segment. Thus each text gets
  /// the prefix `a` before `Uri` encodes it, and loses it after.
  static String _encode(String part) => part.splitMapJoin(
    _escape,
    onMatch: (match) => match[0]!,
    onNonMatch: (text) =>
        text.isEmpty ? '' : Uri(scheme: 'http', host: 'x', pathSegments: ['a$text']).path.substring(2),
  );

  static final RegExp _escape = RegExp('%[0-9A-Fa-f]{2}');

  static String _decode(String part) {
    try {
      return Uri.decodeComponent(part);
    } on Object {
      // The text is not valid percent-encoding or not valid UTF-8. Keep it.
      return part;
    }
  }

  /// Whether [other] has the same origin as this URI.
  ///
  /// The origin is the scheme, the host, and the port. The comparison of
  /// the scheme and the host ignores letter case. If a URI has no port, the
  /// port is the default port of the scheme.
  bool hasSameOrigin(Uri other) =>
      scheme.toLowerCase() == other.scheme.toLowerCase() &&
      host.toLowerCase() == other.host.toLowerCase() &&
      port == other.port;

  /// Returns a copy that uses [port].
  Uri withPort(int port) => replace(port: port);

  /// Returns a copy that uses the user information [info].
  Uri withUserInfo(String info) => replace(userInfo: info);
}
