import 'dart:convert';
import 'dart:typed_data';

import 'headers.dart';
import 'http_failure.dart';
import 'result.dart';

/// The reply of a server to a request.
abstract interface class Response {
  /// The HTTP status code.
  int get status;

  /// The HTTP reason phrase.
  String get reason;

  /// The headers of the response.
  Headers get headers;

  /// The body as bytes.
  ///
  /// The transports give the decoded body. For a response with the header
  /// `Content-Encoding: gzip`, the client of the platform decompresses the
  /// body. The `Content-Encoding` header stays in [headers]. The clients of
  /// `dart:io` and of a browser also send `Accept-Encoding: gzip`.
  List<int> get bytes;

  /// The body as UTF-8 text, or a [DecodeFailure].
  Result<String> get text;
}

/// The default immutable [Response].
///
/// The response keeps a copy of its bytes that cannot change.
final class DefaultResponse implements Response {
  /// Creates a response from its parts, with a copy of [bytes].
  ///
  /// A later change to [bytes] does not change the response.
  DefaultResponse({
    required this.status,
    this.reason = '',
    this.headers = const Headers.empty(),
    List<int> bytes = const [],
  }) : bytes = frozenBytes(bytes);

  DefaultResponse._adopt({required this.status, required this.reason, required this.headers, required this.bytes});

  /// Creates a response that has the UTF-8 bytes of [body].
  factory DefaultResponse.text({
    required int status,
    required String body,
    String reason = '',
    Headers headers = const Headers.empty(),
  }) => DefaultResponse._adopt(
    status: status,
    reason: reason,
    headers: headers,
    bytes: utf8.encode(body).asUnmodifiableView(),
  );

  @override
  final int status;

  @override
  final String reason;

  @override
  final Headers headers;

  /// The body as bytes. The list cannot change.
  @override
  final List<int> bytes;

  /// The body as text.
  ///
  /// The charset of the `Content-Type` header selects the decoder, for
  /// example `iso-8859-1`. The default is UTF-8. For a charset that the
  /// decoder does not know, for example `windows-1252`, it tries UTF-8.
  /// Returns a [DecodeFailure] if the bytes are not valid for the decoder.
  @override
  Result<String> get text => decodeText(bytes, charset: charsetOf(headers));

  /// Returns a copy with the given parts replaced.
  DefaultResponse copyWith({
    int? status,
    String? reason,
    Headers? headers,
    List<int>? bytes,
  }) => DefaultResponse._adopt(
    status: status ?? this.status,
    reason: reason ?? this.reason,
    headers: headers ?? this.headers,
    bytes: bytes == null ? this.bytes : frozenBytes(bytes),
  );

  @override
  String toString() => 'Response($status $reason)';
}

/// Returns a response that uses [bytes] with no copy.
///
/// Only the code of Treble calls this function, with bytes that no other
/// code can change. The public libraries do not export it.
DefaultResponse adoptResponse({
  required int status,
  required List<int> bytes,
  String reason = '',
  Headers headers = const Headers.empty(),
}) => DefaultResponse._adopt(status: status, reason: reason, headers: headers, bytes: bytes);

/// Returns a copy of [bytes] that cannot change.
///
/// The public libraries do not export this function.
List<int> frozenBytes(List<int> bytes) => Uint8List.fromList(bytes).asUnmodifiableView();

/// Decodes [bytes] as text with [charset], or with UTF-8 if [charset] is
/// `null`.
///
/// The decoder knows UTF-8, ISO-8859-1, US-ASCII, and Windows-1252, with
/// their usual names, for example `utf8`, `latin1`, and `cp1252`. For
/// Windows-1252, the decoder tries UTF-8 first, because some servers send
/// UTF-8 with this name. A US-ASCII name decodes as Windows-1252, as in a
/// browser, because such a body often has bytes above 127. For a different charset, the
/// decoder tries UTF-8. A UTF-8 byte order mark at the start is not part of
/// the text. Returns a [DecodeFailure] if the bytes are not valid.
Result<String> decodeText(List<int> bytes, {String? charset}) {
  final name = charset?.trim().toLowerCase();
  if (name == 'windows-1252' || name == 'cp1252' || name == 'x-cp1252' || _asciiNames.contains(name)) {
    // Some servers send UTF-8 with this label. Text in Windows-1252 is
    // almost never valid UTF-8. Thus try UTF-8 first. A body labelled
    // US-ASCII often has other bytes. Decode it as a browser does, as
    // Windows-1252.
    final text = decodeText(bytes);
    return text.isOk ? text : Ok(_decodeWindows1252(bytes));
  }
  final encoding = switch (name) {
    null || 'utf8' => utf8,
    _ => Encoding.getByName(name) ?? utf8,
  };
  try {
    final text = encoding.decode(bytes);
    return Ok(encoding == utf8 && text.startsWith('\uFEFF') ? text.substring(1) : text);
  } on FormatException catch (error) {
    return Err(DecodeFailure('The body is not valid ${encoding.name}.', cause: error));
  }
}

/// The names of US-ASCII. A browser decodes them as Windows-1252.
const Set<String> _asciiNames = {
  'us-ascii',
  'ascii',
  'us',
  'csascii',
  'iso-ir-6',
  'ansi_x3.4-1968',
  'ansi_x3.4-1986',
  'iso_646.irv:1991',
  'iso646-us',
  'ibm367',
  'cp367',
};

/// Returns the charset of the `Content-Type` header in [headers], or `null`.
String? charsetOf(Headers headers) {
  final type = headers.first('content-type');
  if (type == null) return null;
  for (final part in type.split(';').skip(1)) {
    final index = part.indexOf('=');
    if (index < 0) continue;
    if (part.substring(0, index).trim().toLowerCase() != 'charset') continue;
    final value = part.substring(index + 1).trim().replaceAll('"', '');
    return value.isEmpty ? null : value;
  }
  return null;
}

/// Decodes [bytes] as Windows-1252.
///
/// Each byte is a valid character. A byte with no character in the
/// standard, for example `0x81`, becomes the code point of the same value.
String _decodeWindows1252(List<int> bytes) {
  final codes = List<int>.filled(bytes.length, 0);
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i] & 0xff;
    codes[i] = byte >= 0x80 && byte < 0xa0 ? _windows1252[byte - 0x80] : byte;
  }
  return String.fromCharCodes(codes);
}

/// The code points of the Windows-1252 bytes from `0x80` to `0x9F`.
const List<int> _windows1252 = [
  0x20ac, 0x81, 0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, //
  0x02c6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8d, 0x017d, 0x8f, //
  0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, //
  0x02dc, 0x2122, 0x0161, 0x203a, 0x0153, 0x9d, 0x017e, 0x0178, //
];
