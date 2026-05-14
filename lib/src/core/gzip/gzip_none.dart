import '../http_failure.dart';
import '../result.dart';

/// Whether this platform can compress and decompress gzip data.
const bool gzipSupported = false;

const String _message = 'This platform cannot use gzip. Use a platform with dart:io.';

/// Gives a failure, because this platform has no gzip codec.
Result<List<int>> gzipEncode(List<int> bytes, {int level = 6}) => const Err(InvalidRequestFailure(_message));

/// Gives a stream with a failure, because this platform has no gzip codec.
Stream<List<int>> gzipEncodeStream(Stream<List<int>> stream, {int level = 6}) =>
    Stream.error(const InvalidRequestFailure(_message));

/// Gives a failure, because this platform has no gzip codec.
Result<List<int>> gzipDecode(List<int> bytes) => const Err(DecodeFailure(_message));
