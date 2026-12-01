import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'gzip/gzip.dart';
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
  /// optional [contentEncoding]. See [fixesMediaType].
  const EncodedBody.bytes(
    List<int> this.bytes, {
    this.contentType,
    this.contentEncoding,
    this.fixesMediaType = false,
  }) : stream = null,
       _length = null;

  /// Creates data from [stream] with an optional [contentType], an optional
  /// [contentEncoding], and an optional [length] in bytes. See
  /// [fixesMediaType].
  const EncodedBody.stream(
    Stream<List<int>> this.stream, {
    this.contentType,
    this.contentEncoding,
    this.fixesMediaType = false,
    int? length,
  }) : bytes = null,
       _length = length;

  /// The bytes to send, or `null` if the data is a [stream].
  final List<int>? bytes;

  /// The source of the bytes, or `null` if the data is a list of [bytes].
  final Stream<List<int>>? stream;

  /// The value of the `Content-Type` header, or `null`.
  ///
  /// A `Content-Type` header of the request replaces this value, except in
  /// the cases that [contentTypeFor] gives.
  final String? contentType;

  /// Whether the bytes can only have the media type of [contentType].
  ///
  /// If `true`, a `Content-Type` header of the request with a different
  /// media type does not replace [contentType]. A header with the same
  /// media type and different parameters, for example a different
  /// `charset`, replaces it. A [FormBody] sets this value.
  final bool fixesMediaType;

  /// Returns the `Content-Type` value that a transport sends, if [header]
  /// is the `Content-Type` header of the request, or `null`.
  ///
  /// The value is [header], except in these cases:
  ///
  /// - [header] is `null`. Then the value is [contentType].
  /// - [contentType] has a `boundary` parameter, for example the type of a
  ///   [MultipartBody]. The body makes a new boundary each time that it
  ///   encodes the data, so [header] cannot have the correct boundary.
  /// - [fixesMediaType] is `true`, and [header] has a different media type.
  ///
  /// An example is a `Content-Type: application/json` header of an `Api`.
  /// Without these cases, the server cannot read a [MultipartBody] or a
  /// [FormBody] with it.
  String? contentTypeFor(String? header) {
    final type = contentType;
    if (type == null || header == null) return header ?? type;
    final parts = type.split(';');
    if (parts.skip(1).any((part) => part.split('=').first.trim().toLowerCase() == 'boundary')) return type;
    if (fixesMediaType && _mediaTypeOf(header) != _mediaTypeOf(type)) return type;
    return header;
  }

  static String _mediaTypeOf(String type) => type.split(';').first.trim().toLowerCase();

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
      fixesMediaType: true,
    ),
  );

  @override
  String toString() => '$fields';
}

/// A body of parts, encoded as `multipart/form-data`.
final class MultipartBody extends RequestBody {
  /// Creates a body from a copy of [parts].
  ///
  /// A later change to [parts] does not change the body.
  MultipartBody([List<Part> parts = const []]) : parts = List.unmodifiable(parts);

  /// The parts to send, in sequence. The list cannot change.
  final List<Part> parts;

  /// Returns a copy that has new [parts].
  MultipartBody copyWith({List<Part>? parts}) =>
      MultipartBody(parts ?? this.parts);

  @override
  Result<EncodedBody> encode() {
    for (final part in parts) {
      if (part is FilePart && !_mediaType.hasMatch(part.contentType)) {
        return Err(InvalidRequestFailure('The media type "${part.contentType}" is not valid.'));
      }
    }
    final boundary = _boundary();
    final out = BytesBuilder(copy: false);
    void line([String text = '']) => out.add(utf8.encode('$text\r\n'));
    for (final part in parts) {
      line('--$boundary');
      switch (part) {
        case FieldPart(:final name, :final value):
          line('content-disposition: form-data; name="${_escape(name)}"');
          line();
          out.add(utf8.encode(value));
        case FilePart(:final name, :final bytes, :final filename, :final contentType):
          final file = filename == null ? '' : '; filename="${_escape(filename)}"';
          line('content-disposition: form-data; name="${_escape(name)}"$file');
          line('content-type: $contentType');
          line();
          out.add(bytes);
      }
      line();
    }
    line('--$boundary--');
    return Ok(EncodedBody.bytes(out.takeBytes(), contentType: 'multipart/form-data; boundary=$boundary'));
  }

  static final RegExp _mediaType = RegExp(r'^[\w!#$&^.+-]+/[\w!#$&^.+-]+(\s*;[^\r\n]*)?$');

  static const String _chars = '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

  static String _boundary() {
    final random = Random.secure();
    final suffix = String.fromCharCodes(
      List.generate(40, (_) => _chars.codeUnitAt(random.nextInt(_chars.length))),
    );
    return 'treble-boundary-$suffix';
  }

  static String _escape(String value) =>
      value.replaceAll(RegExp(r'\r\n|\r|\n'), '%0D%0A').replaceAll('"', '%22');

  @override
  String toString() => '<${parts.length} parts>';
}

/// A body that is a stream of bytes.
///
/// A reader can read a stream only one time. Thus a wire cannot send this
/// body again.
final class StreamBody extends RequestBody {
  /// Creates a body from [stream] with an optional [length] in bytes.
  const StreamBody(this.stream, {this.length});

  /// The source of the bytes.
  final Stream<List<int>> stream;

  /// The number of bytes in the stream, or `null` if it is not known.
  final int? length;

  @override
  bool get repeatable => false;

  @override
  Result<EncodedBody> encode() =>
      Ok(EncodedBody.stream(stream, length: length));

  @override
  String toString() => '<stream>';
}

/// A body that compresses a different [body] with gzip.
///
/// The transport sends the header `Content-Encoding: gzip`, and the
/// `Content-Type` of [body]. Use it for a large body, for example a big JSON
/// document, to a server that accepts gzip data.
///
/// ```dart
/// await api.post('reports', body: GzipBody(JsonBody(report)));
/// ```
///
/// The body is repeatable if [body] is repeatable. A [StreamBody] stays a
/// stream, and the compressed length is not known.
///
/// Only a platform with `dart:io` can compress data. On a different
/// platform, for example the web, [encode] returns an
/// [InvalidRequestFailure]. To compress only where it is possible, use
/// `GzipRequestWire`.
final class GzipBody extends RequestBody {
  /// Creates a body that compresses [body] with gzip at [level].
  ///
  /// The [level] is from 1 (fast) to 9 (small). The default is 6.
  const GzipBody(this.body, {this.level = 6});

  /// The body to compress.
  final RequestBody body;

  /// The compression level, from 1 (fast) to 9 (small).
  final int level;

  @override
  bool get repeatable => body.repeatable;

  @override
  Result<EncodedBody> encode() {
    if (level < 1 || level > 9) {
      return Err(InvalidRequestFailure('The gzip level $level is not from 1 to 9.'));
    }
    switch (body.encode()) {
      case Err(:final failure):
        return Err(failure);
      case Ok(value: EncodedBody(:final contentEncoding?)):
        return Err(InvalidRequestFailure('The body has the content encoding "$contentEncoding" already.'));
      case Ok(value: EncodedBody(:final stream?, :final contentType)):
        return Ok(
          EncodedBody.stream(
            gzipEncodeStream(stream, level: level),
            contentType: contentType,
            contentEncoding: 'gzip',
          ),
        );
      case Ok(value: EncodedBody(:final bytes, :final contentType)):
        return gzipEncode(bytes ?? const [], level: level).map(
          (compressed) => EncodedBody.bytes(compressed, contentType: contentType, contentEncoding: 'gzip'),
        );
    }
  }

  @override
  String toString() => '<gzip> $body';
}

/// One part of a [MultipartBody].
sealed class Part {
  /// Creates a part for the form field [name].
  const Part(this.name);

  /// The name of the form field.
  final String name;
}

/// A [Part] that is a text field.
final class FieldPart extends Part {
  /// Creates a text field [name] with [value].
  const FieldPart(super.name, this.value);

  /// The text of the field.
  final String value;
}

/// A [Part] that is a file.
final class FilePart extends Part {
  /// Creates a file field [name] from a copy of [bytes].
  ///
  /// A later change to [bytes] does not change the part.
  FilePart(
    super.name,
    List<int> bytes, {
    this.filename,
    this.contentType = 'application/octet-stream',
  }) : bytes = frozenBytes(bytes);

  /// The content of the file. The list cannot change.
  final List<int> bytes;

  /// The name of the file, or `null`.
  final String? filename;

  /// The media type of the file.
  final String contentType;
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
