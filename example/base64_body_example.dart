import 'dart:convert';

import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// A body that sends bytes as base64 text.
///
/// Treble does not supply this body. It shows how to extend [RequestBody].
final class Base64Body extends RequestBody {
  /// Creates a body from [bytes].
  const Base64Body(this.bytes);

  /// Creates a body from the UTF-8 bytes of [text].
  factory Base64Body.text(String text) => Base64Body(utf8.encode(text));

  /// The bytes to encode.
  final List<int> bytes;

  @override
  Result<EncodedBody> encode() => Ok(
    EncodedBody.bytes(
      ascii.encode(base64.encode(bytes)),
      contentType: 'application/base64',
    ),
  );

  @override
  String toString() => '<${bytes.length} bytes as base64>';
}

/// Sends a base64 body to a local mock server and prints what the server
/// received.
Future<void> main() async {
  final container = MkServerContainer()..next(MkAnswer(status: 201));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final result = await Request(
    uri: home.appendPath('files'),
    method: HttpMethod.put,
    body: Base64Body.text('Hello, Treble!'),
    wire: const HttpWire(),
  ).fetch();
  print('Status: ${result.valueOrNull?.status}');

  final query = container.take().valueOrNull;
  final text = query?.text.valueOrNull ?? '';
  print('Content-Type: ${query?.headers.first('Content-Type')}');
  print('Body: $text');
  print('Decoded: ${utf8.decode(base64.decode(text))}');
  await container.stop();
}
