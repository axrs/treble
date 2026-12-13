import 'dart:typed_data';

import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/request_body.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import 'mk_container.dart';
import 'mk_query.dart';
import 'mk_queue.dart';

/// A mock transport that gives prepared answers without a network.
///
/// Use it as the wire of an `Api` or a [Request] in a unit test. It has the
/// same answers and records as `MkServerContainer`. But it does not start a
/// server, and it works on each platform.
///
/// ```dart
/// final mock = MkWire()
///   ..next(MkAnswer.json(201, {'id': 7}), condition: hasRoute(HttpMethod.post, '/users'));
/// final api = Api(base: Uri.parse('https://api.test'), wire: mock);
///
/// final result = await api.post('users', body: JsonBody({'name': 'Jeff'}));
/// expect(result.valueOrNull?.status, 201);
/// expect(mock.take().valueOrNull, hasJson({'name': 'Jeff'}));
/// expect(mock.unused, 0);
/// ```
///
/// The wire encodes the request body and the headers as a transport does.
/// Thus the values of one header name are on one line, divided by `, `. If
/// no answer agrees with a request, the wire gives a response with status
/// 500. If the body stream fails, the wire gives a [ConnectionFailure].
///
/// The response has the headers that a client receives. The values of one
/// header name are joined with `, `, except the values of `Set-Cookie` and
/// `Location`.
///
/// A server cannot send some answers. Examples are an answer with a header
/// value that is not ASCII, and an answer with a status that does not have
/// three digits. For such an answer, the wire gives a response with status
/// 500 and a body that tells the problem, as `MkServerContainer` does.
///
/// For an answer with the header `Content-Encoding: gzip`, the wire
/// decompresses the body, as a client of the platform does. Thus give the
/// compressed bytes to `MkAnswer`. If the bytes are not valid gzip data, the
/// wire gives a [DecodeFailure].
///
/// A response to a `HEAD` request has no body, as on the network. A
/// response with status 1xx, 204, or 304 also has no body.
final class MkWire with MkQueue implements NamedWire, MkAnswers {
  /// Creates a mock with no answers.
  ///
  /// If [verboseLog] is not `null`, the mock writes each step to it. See
  /// [MkAnswers.verboseLog].
  MkWire({void Function(String message)? verboseLog}) {
    this.verboseLog = verboseLog;
  }

  @override
  String get name => 'MkWire';

  @override
  Future<Result<Response>> send(Request request) async {
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    if (request.validate() case Err(:final failure)) return Err(failure);
    final EncodedBody encoded;
    switch (request.body.encode()) {
      case Ok(:final value):
        encoded = value;
      case Err(:final failure):
        return Err(failure);
    }
    final bytes = BytesBuilder(copy: false);
    final stream = encoded.stream;
    if (stream != null) {
      try {
        await stream.forEach(bytes.add);
      } on HttpFailure catch (failure) {
        return Err(failure);
      } on Object catch (error) {
        return Err(ConnectionFailure('The body cannot be read.', cause: error));
      }
    } else {
      bytes.add(encoded.bytes ?? const []);
    }
    var sent = request.headers;
    final header = sent.contains('content-type') ? sent.values('content-type').join(', ') : null;
    final type = encoded.contentTypeFor(header);
    if (type != null && type != header) sent = sent.reset('content-type').add('content-type', type);
    final encoding = encoded.contentEncoding;
    if (encoding != null && !sent.contains('content-encoding')) sent = sent.add('content-encoding', encoding);
    final query = MkQuery(
      method: request.method,
      uri: request.uri,
      headers: joinedHeaders(sent),
      body: bytes.takeBytes(),
    );
    if (request.cancelToken?.isCancelled ?? false) return const Err(CancelledFailure());
    final answer = this.answer(query);
    if (answer == null) {
      return Ok(DefaultResponse.text(status: 500, reason: 'Internal Server Error', body: 'No matching answers found.'));
    }
    // A server cannot send some answers. Reply as MkServerContainer does.
    if (answerProblem(answer) case final problem?) {
      verbose(() => 'the answer is not valid: $problem');
      return Ok(DefaultResponse.text(status: 500, reason: 'Internal Server Error', body: answerProblemText(problem)));
    }
    // A client joins the values of one header name, except Set-Cookie.
    final headers = receivedHeaders(answer.headers);
    // A reply to HEAD, and a reply with status 1xx, 204, or 304, has no
    // body on the network. Do the same.
    if (StreamedResponse.bodyLength(
          announced: null,
          method: request.method.value,
          status: answer.status,
          headers: const Headers.empty(),
        ) ==
        0) {
      return Ok(adoptResponse(status: answer.status, reason: answer.reason, headers: headers, bytes: const []));
    }
    // A client of the platform decompresses a gzip response. Do the same.
    return decodeContent(answer.body, headers).map(
      (bytes) => adoptResponse(
        status: answer.status,
        reason: answer.reason,
        headers: headers,
        bytes: frozenBytes(bytes),
      ),
    );
  }
}
