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
