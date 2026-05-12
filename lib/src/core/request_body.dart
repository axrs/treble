import 'dart:convert';

import 'http_failure.dart';
import 'response.dart';
import 'result.dart';

/// The body of an HTTP request.
///
/// The set of body types is open. Extend this class to send a format that
/// Treble does not supply, for example CBOR or EDN. Make each subclass
/// immutable.
///
/// ```dart
/// final class CborBody extends RequestBody {
///   const CborBody(this.value);
///
///   final Object? value;
///
///   @override
///   Result<EncodedBody> encode() => Ok(
///     EncodedBody.bytes(cbor.encode(value), contentType: 'application/cbor'),
///   );
/// }
/// ```
abstract class RequestBody {
  /// Creates a body.
  const RequestBody();

  /// Whether [encode] can supply the data more than one time.
  ///
  /// A wire does not send the request again if this value is `false`.
  bool get repeatable => true;

  /// Encodes this body into the data that a wire sends.
  ///
  /// Returns an [InvalidRequestFailure] if this method cannot encode the
  /// data.
  Result<EncodedBody> encode();
}

/// The encoded data of a [RequestBody].
///
/// The data is a list of [bytes] or a [stream] of bytes.
final class EncodedBody {
  /// Creates data from [bytes] with an optional [contentType] and an
  /// optional [contentEncoding].
  const EncodedBody.bytes(List<int> this.bytes, {this.contentType, this.contentEncoding})
    : stream = null,
      _length = null;

  /// Creates data from [stream] with an optional [contentType], an optional
  /// [contentEncoding], and an optional [length] in bytes.
  const EncodedBody.stream(
    Stream<List<int>> this.stream, {
    this.contentType,
    this.contentEncoding,
    int? length,
  }) : bytes = null,
       _length = length;

  /// The bytes to send, or `null` if the data is a [stream].
  final List<int>? bytes;

  /// The source of the bytes, or `null` if the data is a list of [bytes].
  final Stream<List<int>>? stream;

  /// The value of the `Content-Type` header, or `null`.
  ///
  /// A `Content-Type` header of the request replaces this value.
  final String? contentType;

  /// The value of the `Content-Encoding` header, for example `gzip`, or
  /// `null`.
  ///
  /// A `Content-Encoding` header of the request replaces this value.
  final String? contentEncoding;

  final int? _length;

  /// The number of bytes, or `null` if it is not known.
  int? get length => bytes?.length ?? _length;
}

/// A body that has no data.
final class EmptyBody extends RequestBody {
  /// Creates a body that has no data.
  const EmptyBody();

  @override
  Result<EncodedBody> encode() => const Ok(EncodedBody.bytes([]));

  @override
  String toString() => '';
}

/// A body that is text, encoded as UTF-8.
final class TextBody extends RequestBody {
  /// Creates a body from [text].
  const TextBody(this.text);

  /// The text to send.
  final String text;

  @override
  Result<EncodedBody> encode() => Ok(
    EncodedBody.bytes(
      utf8.encode(text),
      contentType: 'text/plain; charset=utf-8',
    ),
  );

  @override
  String toString() => text;
}

/// A body that is a list of bytes.
final class BytesBody extends RequestBody {
  /// Creates a body from a copy of [bytes].
  ///
  /// A later change to [bytes] does not change the body.
  BytesBody(List<int> bytes) : bytes = frozenBytes(bytes);

  /// The bytes to send. The list cannot change.
  final List<int> bytes;

  @override
  Result<EncodedBody> encode() => Ok(EncodedBody.bytes(bytes));

  @override
  String toString() => '<${bytes.length} bytes>';
}

/// A body that is a value, encoded as JSON.
final class JsonBody extends RequestBody {
  /// Creates a body from a copy of the [json] value.
  ///
  /// The body copies each [Map] and [List] in [json]. Thus a later change
  /// to them does not change the body. The body does not copy an object of a
  /// different type, for example an object with a `toJson` method. If a [Map] or
  /// a [List] contains itself, [encode] returns an [InvalidRequestFailure].
  JsonBody(Object? json) : json = _frozenJson(json, Set.identity());

  /// The value to encode, for example a [Map] or a [List]. Each [Map] and
  /// [List] in it cannot change.
  final Object? json;

  @override
  Result<EncodedBody> encode() {
    try {
      return Ok(
        EncodedBody.bytes(
          utf8.encode(jsonEncode(json)),
          contentType: 'application/json; charset=utf-8',
        ),
      );
    } on Object catch (error) {
      return Err(
        InvalidRequestFailure(
          'The value cannot be encoded as JSON.',
          cause: error,
        ),
      );
    }
  }

  @override
  String toString() => '$json';
}

/// A body of form fields, encoded as `application/x-www-form-urlencoded`.
final class FormBody extends RequestBody {
  /// Creates a body from a copy of [fields].
  ///
  /// A later change to [fields] does not change the body.
  FormBody([Map<String, List<String>> fields = const {}])
    : fields = Map.unmodifiable({
        for (final MapEntry(:key, :value) in fields.entries) key: List<String>.unmodifiable(value),
      });

  /// The values of each field name. The map and its lists cannot change.
  final Map<String, List<String>> fields;

  /// Returns a copy that has new [fields].
  FormBody copyWith({Map<String, List<String>>? fields}) =>
      FormBody(fields ?? this.fields);

  /// Returns a copy that has one more [value] for the field [name].
  FormBody param(String name, Object value) => FormBody({
    ...fields,
    name: [...?fields[name], '$value'],
  });

  @override
  Result<EncodedBody> encode() => Ok(
    EncodedBody.bytes(
      utf8.encode(
        [
          for (final MapEntry(:key, value: values) in fields.entries)
            for (final value in values)
              '${Uri.encodeQueryComponent(key)}='
                  '${Uri.encodeQueryComponent(value)}',
        ].join('&'),
      ),
      contentType: 'application/x-www-form-urlencoded; charset=utf-8',
    ),
  );

  @override
  String toString() => '$fields';
}

/// Returns a copy of [value] in which each [Map] and [List] cannot change.
///
/// The [parents] are the maps and lists that contain [value]. A map or a
/// list that contains itself becomes a [_Cycle], which JSON cannot encode.
Object? _frozenJson(Object? value, Set<Object> parents) {
  if (value is! Map && value is! List) return value;
  if (!parents.add(value!)) return const _Cycle();
  try {
    return switch (value) {
      Map<String, Object?>() => Map<String, Object?>.unmodifiable({
        for (final MapEntry(:key, value: item) in value.entries) key: _frozenJson(item, parents),
      }),
      Map<Object?, Object?>() => Map<Object?, Object?>.unmodifiable({
        for (final MapEntry(:key, value: item) in value.entries) key: _frozenJson(item, parents),
      }),
      List<Object?>() => List<Object?>.unmodifiable([for (final item in value) _frozenJson(item, parents)]),
      _ => value,
    };
  } finally {
    parents.remove(value);
  }
}

/// A marker for a map or a list that contains itself.
final class _Cycle {
  const _Cycle();

  @override
  String toString() => '<cycle>';
}
