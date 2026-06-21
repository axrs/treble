import 'dart:convert';

import '../core/http_failure.dart';
import '../core/result.dart';
import 'response_view.dart';

/// A view of a response that decodes the body as JSON.
final class JsonResponse extends ResponseView {
  /// Creates a view of the `origin` response.
  const JsonResponse(super.origin);

  /// Decodes the body as JSON.
  ///
  /// Returns a [DecodeFailure] if the body is not valid UTF-8 or not valid
  /// JSON.
  Result<Object?> json() => switch (text) {
    Ok(:final value) => _decode(value),
    Err(:final failure) => Err(failure),
  };

  /// Decodes the body as JSON and changes the value with [decoder].
  ///
  /// Returns a [DecodeFailure] if the body is not valid UTF-8 or not valid
  /// JSON. Otherwise returns the result of [decoder].
  ///
  /// If [decoder] throws, this method returns a [DecodeFailure]. The error is
  /// its cause. For example, [decoder] can throw for a value of the wrong
  /// type.
  ///
  /// ```dart
  /// final Result<User> user = response.json.decode(User.fromJson);
  /// ```
  Result<T> decode<T>(Result<T> Function(Object? json) decoder) => json().andThen((value) {
    try {
      return decoder(value);
    } on Object catch (error) {
      return Err(DecodeFailure('The JSON value cannot be decoded.', cause: error));
    }
  });

  /// Checks that the JSON body has a value at [path].
  ///
  /// The [path] is a list of keys divided by `.`, for example
  /// `user.emails.0`. A key of a list is its index in decimal, with no sign
  /// and no leading zero. Returns an
  /// [AssertionFailure] if a key is not found.
  Result<JsonResponse> assertJson(String path) => switch (json()) {
    Ok(:final value) =>
      _has(value, path.split('.'))
          ? Ok(this)
          : Err(
              AssertionFailure(
                'The JSON body does not contain "$path".',
                response: this,
              ),
            ),
    Err(:final failure) => Err(failure),
  };

  static Result<Object?> _decode(String text) {
    try {
      return Ok(jsonDecode(text));
    } on FormatException catch (error) {
      return Err(DecodeFailure('The body is not valid JSON.', cause: error));
    }
  }

  static final RegExp _index = RegExp(r'^(?:0|[1-9][0-9]*)$');

  static bool _has(Object? node, List<String> keys) {
    var current = node;
    for (final key in keys) {
      if (current is Map<String, Object?> && current.containsKey(key)) {
        current = current[key];
        continue;
      }
      // A list index is a plain decimal number, as in a JSON Pointer: no
      // sign, no space, and no leading zero.
      final index = _index.hasMatch(key) ? int.tryParse(key) : null;
      if (current is List<Object?> && index != null && index >= 0 && index < current.length) {
        current = current[index];
        continue;
      }
      return false;
    }
    return true;
  }
}
