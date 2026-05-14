import 'dart:io';

import '../http_failure.dart';
import '../result.dart';

/// Whether this platform can compress and decompress gzip data.
const bool gzipSupported = true;

/// Returns [bytes] compressed with gzip at [level].
Result<List<int>> gzipEncode(List<int> bytes, {int level = 6}) {
  try {
    return Ok(GZipCodec(level: level).encode(bytes));
  } on Object catch (error) {
    return Err(InvalidRequestFailure('The body cannot be compressed with gzip.', cause: error));
  }
}

/// Returns the bytes of [stream] compressed with gzip at [level].
Stream<List<int>> gzipEncodeStream(Stream<List<int>> stream, {int level = 6}) =>
    stream.transform(GZipCodec(level: level).encoder);

/// Returns the decompressed bytes of the gzip data [bytes].
Result<List<int>> gzipDecode(List<int> bytes) {
  try {
    return Ok(gzip.decode(bytes));
  } on Object catch (error) {
    return Err(DecodeFailure('The body is not valid gzip data.', cause: error));
  }
}
