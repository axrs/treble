import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/http_method.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../mock/mk_container.dart';
import '../mock/mk_query.dart';
import '../mock/mk_queue.dart';

/// An [MkContainer] that runs a real HTTP server on the local computer.
///
/// If no answer agrees with a request, the server replies with status 500. A
/// server cannot send some answers, for example an answer with a header
/// value that is not ASCII. For such an answer, the server replies with
/// status 500 and a body that tells the problem, as `MkWire` does. The
/// server joins the values of one header name on one line, divided by `, `,
/// as `MkWire` does.
///
/// A reply with status 1xx, 204, or 304 has no body, as in `MkWire`. The
/// server cannot send the `Content-Length` and `Transfer-Encoding` headers
/// of such an answer. Thus it leaves them out.
final class MkServerContainer with MkQueue implements MkContainer {
  /// Creates a container with no answers. Call [start] to start it.
  ///
  /// If [verboseLog] is not `null`, the container writes each step to it.
  /// See [MkAnswers.verboseLog].
  MkServerContainer({void Function(String message)? verboseLog}) {
    this.verboseLog = verboseLog;
  }

  HttpServer? _server;
  Uri _home = Uri(scheme: 'http', host: '127.0.0.1', path: '/');

  @override
  Future<Result<Uri>> start({int port = 0}) async {
    if (_server != null) {
      return const Err(InvalidRequestFailure('The container is in operation.'));
    }
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      server.defaultResponseHeaders.clear();
      server.listen(_serve);
      _server = server;
      _home = _home.replace(port: server.port);
      verbose(() => 'started at $_home');
      return Ok(_home);
    } on Object catch (error) {
      return Err(
        ConnectionFailure('The container cannot start.', cause: error),
      );
    }
  }

  @override
  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
    if (server != null) verbose(() => 'stopped');
  }

  @override
  Uri get home => _home;

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final body = BytesBuilder(copy: false);
      await request.forEach(body.add);
      // The server divides a header value at each comma. Join the values
      // again, so that a query has the headers that the client sent.
      var headers = const Headers.empty();
      request.headers.forEach((name, values) {
        for (final value in values) {
          headers = headers.add(name, value);
        }
      });
      headers = joinedHeaders(headers);
      final query = MkQuery(
        method: HttpMethod(request.method),
        uri: request.requestedUri,
        headers: headers,
        body: body.takeBytes(),
      );
      final answer = this.answer(query);
      final problem = answer == null ? null : answerProblem(answer);
      if (answer == null) {
        response.statusCode = HttpStatus.internalServerError;
        response.write('No matching answers found.');
      } else if (problem != null) {
        verbose(() => 'the answer is not valid: $problem');
        response
          ..statusCode = HttpStatus.internalServerError
          ..reasonPhrase = 'Internal Server Error'
          ..add(utf8.encode(answerProblemText(problem)));
      } else {
        // A reply to HEAD, and a reply with status 1xx, 204, or 304, has no
        // body on the network. A body would stay on the connection and
        // break the next reply. Do the same as MkWire.
        final head = request.method.toUpperCase() == 'HEAD';
        final bodyless =
            StreamedResponse.bodyLength(
              announced: null,
              method: request.method,
              status: answer.status,
              headers: const Headers.empty(),
            ) ==
            0;
        response
          ..statusCode = answer.status
          // Send the reason as it is. An empty reason stays empty, as in
          // MkWire.
          ..reasonPhrase = answer.reason;
        for (final entry in answer.headers.entries) {
          // The server cannot send these headers with no body, except for
          // HEAD. It closes the connection with no reply.
          if (bodyless && !head && _framing.contains(entry.key.toLowerCase())) continue;
          response.headers.add(entry.key, entry.value);
        }
        if (bodyless) {
          // A reply to HEAD tells the size of the body that GET gives.
          if (head) response.contentLength = answer.body.length;
        } else {
          response.contentLength = answer.body.length;
          response.add(answer.body);
        }
      }
      await response.close();
    } on Object catch (error) {
      await _fail(response, error);
    }
  }

  /// The headers that give the size of a body. A reply with status 1xx,
  /// 204, or 304 does not send them.
  static const Set<String> _framing = {'content-length', 'transfer-encoding'};

  /// Sends a reply with status 500 for [error], if the headers were not
  /// sent. Then closes the reply, so that the client does not wait.
  static Future<void> _fail(HttpResponse response, Object error) async {
    try {
      response
        ..statusCode = HttpStatus.internalServerError
        ..reasonPhrase = 'Internal Server Error'
        ..contentLength = -1;
      response.headers
        ..clear()
        ..set(HttpHeaders.contentTypeHeader, 'text/plain; charset=utf-8');
      response.add(utf8.encode('The container cannot reply: $error'));
    } on Object {
      // The headers were sent before. The client gets a short body.
    }
    try {
      await response.close();
    } on Object {
      // The client closed the connection. No reply is possible.
    }
  }
}
