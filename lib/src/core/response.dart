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
  /// decoder does not know, for example `shift_jis`, it tries UTF-8. See
  /// [decodeText] for the known charsets. Returns a [DecodeFailure] if the
  /// bytes are not valid for the decoder.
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
/// The decoder knows the names of UTF-8, Windows-1252, and ISO-8859-15 that
/// a browser knows (see the WHATWG Encoding standard). The comparison of a
/// name ignores letter case, `-`, `_`, and spaces. Thus `latin-1`,
/// `ISO8859-1`, and `iso_8859-1` are one name.
///
/// As in a browser, the names of ISO-8859-1 and US-ASCII decode as
/// Windows-1252. These bodies often have bytes of Windows-1252. For
/// Windows-1252 and ISO-8859-15, the decoder tries UTF-8 first, because
/// some servers send UTF-8 with these names. Text in these charsets is
/// almost never valid UTF-8. For a different charset, the decoder tries
/// UTF-8. A UTF-8 byte order mark at the start is not part of the text.
/// Returns a [DecodeFailure] if the bytes are not valid.
Result<String> decodeText(List<int> bytes, {String? charset}) {
  final label = charset == null ? null : _label(charset);
  final table = switch (label) {
    final name? when _windows1252Labels.contains(name) => _windows1252,
    final name? when _latin9Labels.contains(name) => _latin9,
    _ => null,
  };
  if (table == null) return _decodeUtf8(bytes);
  final text = _decodeUtf8(bytes);
  return text.isOk ? text : Ok(_decodeSingleByte(bytes, table));
}

Result<String> _decodeUtf8(List<int> bytes) {
  try {
    final text = utf8.decode(bytes);
    return Ok(text.startsWith('\uFEFF') ? text.substring(1) : text);
  } on FormatException catch (error) {
    return Err(DecodeFailure('The body is not valid utf-8.', cause: error));
  }
}

/// Returns [charset] in lower case with no `-`, `_`, or white space.
String _label(String charset) => charset.trim().toLowerCase().replaceAll(RegExp(r'[-_\s]'), '');

/// The names that decode as Windows-1252: the names of Windows-1252,
/// ISO-8859-1, and US-ASCII, as [_label] gives them.
const Set<String> _windows1252Labels = {
  'windows1252',
  'cp1252',
  'xcp1252',
  'iso88591',
  'iso88591:1987',
  'isoir100',
  'l1',
  'latin1',
  'csisolatin1',
  'cp819',
  'ibm819',
  'usascii',
  'ascii',
  'us',
  'csascii',
  'isoir6',
  'ansix3.41968',
  'ansix3.41986',
  'iso646.irv:1991',
  'iso646us',
  'ibm367',
  'cp367',
};

/// The names of ISO-8859-15, as [_label] gives them.
const Set<String> _latin9Labels = {'iso885915', 'l9', 'latin9', 'csisolatin9'};

/// Returns the charset of the `Content-Type` header in [headers], or `null`.
///
/// The function reads the parameters after the media type, as RFC 9110
/// specifies. A parameter value can be a quoted text. A `;` or a `charset`
/// in a quoted text is part of that value. Thus
/// `multipart/related; type="text/xml; charset=x"; charset=utf-8` gives
/// `utf-8`. In a quoted text, a `\` makes the next character part of the
/// text, also a `"`. The function returns the first `charset` parameter. It
/// returns `null` for an empty value.
String? charsetOf(Headers headers) {
  final type = headers.first('content-type');
  if (type == null) return null;
  for (final (name, value) in _parameters(type)) {
    if (name != 'charset') continue;
    final charset = value.trim();
    return charset.isEmpty ? null : charset;
  }
  return null;
}

/// Returns the name and the value of each parameter of the media [type].
///
/// The names are in lower case. A quoted value has no quotes and no `\`
/// escapes. A quoted value with no closing quote continues to the end of
/// [type].
Iterable<(String, String)> _parameters(String type) sync* {
  var i = type.indexOf(';');
  if (i < 0) return;
  while (i < type.length) {
    // Skip the `;` and the white space before the name.
    while (i < type.length && (type[i] == ';' || type[i] == ' ' || type[i] == '\t')) {
      i++;
    }
    final nameStart = i;
    while (i < type.length && type[i] != '=' && type[i] != ';') {
      i++;
    }
    final name = type.substring(nameStart, i).trim().toLowerCase();
    if (i >= type.length || type[i] == ';') continue;
    i++; // The `=`.
    while (i < type.length && (type[i] == ' ' || type[i] == '\t')) {
      i++;
    }
    final String value;
    if (i < type.length && type[i] == '"') {
      final buffer = StringBuffer();
      i++;
      while (i < type.length && type[i] != '"') {
        if (type[i] == '\\' && i + 1 < type.length) i++;
        buffer.write(type[i]);
        i++;
      }
      i++; // The closing quote.
      value = buffer.toString();
      // Skip the text after the quoted value, up to the next `;`.
      while (i < type.length && type[i] != ';') {
        i++;
      }
    } else {
      final valueStart = i;
      while (i < type.length && type[i] != ';') {
        i++;
      }
      value = type.substring(valueStart, i);
    }
    if (name.isNotEmpty) yield (name, value);
  }
}

/// Decodes [bytes] with [table], the code points of the bytes from `0x80`
/// to `0xFF` that differ from ISO-8859-1.
///
/// Each byte is a valid character. A byte that [table] does not have is
/// the code point of the same value.
String _decodeSingleByte(List<int> bytes, Map<int, int> table) => String.fromCharCodes([
  for (final byte in bytes) table[byte & 0xff] ?? byte & 0xff,
]);

/// The code points of the Windows-1252 bytes from `0x80` to `0x9F`. The
/// bytes `0x81`, `0x8D`, `0x8F`, `0x90`, and `0x9D` have no character, and
/// keep the code point of the same value.
const Map<int, int> _windows1252 = {
  0x80: 0x20ac, 0x82: 0x201a, 0x83: 0x0192, 0x84: 0x201e, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, //
  0x88: 0x02c6, 0x89: 0x2030, 0x8a: 0x0160, 0x8b: 0x2039, 0x8c: 0x0152, 0x8e: 0x017d, //
  0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201c, 0x94: 0x201d, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, //
  0x98: 0x02dc, 0x99: 0x2122, 0x9a: 0x0161, 0x9b: 0x203a, 0x9c: 0x0153, 0x9e: 0x017e, 0x9f: 0x0178, //
};

/// The code points of the ISO-8859-15 bytes that differ from ISO-8859-1.
const Map<int, int> _latin9 = {
  0xa4: 0x20ac,
  0xa6: 0x0160,
  0xa8: 0x0161,
  0xb4: 0x017d,
  0xb8: 0x017e,
  0xbc: 0x0152,
  0xbd: 0x0153,
  0xbe: 0x0178,
};
