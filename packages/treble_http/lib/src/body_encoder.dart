import 'package:http/http.dart' as http;
import 'package:treble/treble.dart';

import 'idle_limit.dart';

/// Changes [request] into a `package:http` request that an abort can stop.
///
/// The [abortTrigger] aborts the request when it completes. If [onProgress]
/// is not `null`, the body is a stream that calls [onProgress]. The stream
/// calls it when the client starts to read, at each part that the client
/// takes, and at the end. Returns an [InvalidRequestFailure] if this
/// function cannot encode the request data.
Result<http.BaseRequest> encodeRequest(
  Request request, {
  Future<void>? abortTrigger,
  bool followRedirects = false,
  void Function()? onProgress,
}) {
  try {
    if (request.validate() case Err(:final failure)) return Err(failure);
    final http.BaseRequest encoded;
    final EncodedBody body;
    switch (request.body.encode()) {
      case Ok(:final value):
        body = value;
        encoded = _build(request, value, abortTrigger, onProgress);
      case Err(:final failure):
        return Err(failure);
    }
    encoded.followRedirects = followRedirects;
    request.headers.toMap().forEach((name, values) {
      encoded.headers[name] = values.join(name == 'cookie' ? '; ' : ', ');
    });
    final type = body.contentTypeFor(encoded.headers['content-type']);
    if (type != null) encoded.headers['content-type'] = type;
    return Ok(encoded);
  } on Object catch (error) {
    return Err(
      InvalidRequestFailure('The request cannot be encoded.', cause: error),
    );
  }
}

http.BaseRequest _build(
  Request request,
  EncodedBody body,
  Future<void>? trigger,
  void Function()? progress,
) {
  final method = request.method.value;
  final uri = request.uri;
  final stream = body.stream;
  final http.BaseRequest encoded;
  if (progress != null) {
    // The same headers as below: the length of bytes is known, also 0.
    final bytes = body.bytes ?? const <int>[];
    encoded = _StreamRequest(method, uri, watchStream(stream ?? partsOf(bytes), progress), trigger)
      ..contentLength = stream == null ? bytes.length : body.length;
  } else if (stream != null) {
    encoded = _StreamRequest(method, uri, stream, trigger)
      ..contentLength = body.length;
  } else {
    final buffered = http.AbortableRequest(method, uri, abortTrigger: trigger);
    final bytes = body.bytes;
    if (bytes != null && bytes.isNotEmpty) buffered.bodyBytes = bytes;
    encoded = buffered;
  }
  final type = body.contentType;
  if (type != null) encoded.headers['content-type'] = type;
  final encoding = body.contentEncoding;
  if (encoding != null) encoded.headers['content-encoding'] = encoding;
  return encoded;
}

final class _StreamRequest extends http.BaseRequest with http.Abortable {
  _StreamRequest(super.method, super.url, this._stream, this.abortTrigger);

  final Stream<List<int>> _stream;

  @override
  final Future<void>? abortTrigger;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_stream);
  }
}
