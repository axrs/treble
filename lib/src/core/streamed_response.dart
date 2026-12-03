import 'dart:async';
import 'dart:typed_data';

import 'headers.dart';
import 'http_failure.dart';
import 'response.dart';
import 'result.dart';

/// A reply of a server whose body arrives as a stream of bytes.
///
/// A transport gives this reply when the status and the headers arrive.
/// Then the [body] gives the bytes as the server sends them. Use it for a
/// large body, for example a file download, that must not be in memory at
/// one time.
///
/// ```dart
/// final saved = await api
///     .stream('files/report.pdf')
///     .flatMap((s) => s.assertSuccess())
///     .flatMap((s) => s.pipe(file.openWrite()));
/// ```
///
/// Read the [body] one time only. Read it fully, or call [discard], to
/// release the connection. A body that you do not read keeps its connection
/// open. With a pool of connections, other requests can then wait for a
/// free connection. To limit this time, set `Timeouts.request` or add a
/// `OneMinuteWire`.
///
/// `Timeouts.request` applies to the full transfer, also to the body. For a
/// long download, use `Timeouts.socket` in its place. It stops a transfer
/// that stalls, but not a transfer that is slow and continues. It does not
/// run while your code pauses the [body]. If the transfer fails, the [body]
/// stream gives an [HttpFailure] as an error event, and then closes. The
/// methods [read], [pipe], and [discard] return a [Result] and do not throw.
final class StreamedResponse {
  /// Creates a reply from its parts.
  const StreamedResponse({
    required this.status,
    required this.body,
    this.reason = '',
    this.headers = const Headers.empty(),
    this.length,
  });

  /// Creates a reply that streams the body of [response].
  factory StreamedResponse.of(Response response) => StreamedResponse(
    status: response.status,
    reason: response.reason,
    headers: response.headers,
    body: response.bytes.isEmpty ? const Stream.empty() : Stream.value(response.bytes),
    length: response.bytes.length,
  );

  /// The HTTP status code.
  final int status;

  /// The HTTP reason phrase.
  final String reason;

  /// The headers of the reply.
  final Headers headers;

  /// The body as a single-subscription stream of bytes.
  final Stream<List<int>> body;

  /// The number of bytes that the [body] gives, or `null` if it is not
  /// known.
  ///
  /// The value is `0` for a reply that has no body. Examples are a reply to
  /// a `HEAD` request and a reply with status 204 or 304.
  ///
  /// The value is `null` if the client decodes the body, for example from
  /// gzip. Then the `Content-Length` header gives the encoded size.
  final int? length;

  /// Returns the [length] of a body from the parts of a reply.
  ///
  /// The [announced] value is the `Content-Length` of the server, or `null`.
  /// A transport uses this function to give a correct [length].
  static int? bodyLength({
    required int? announced,
    required String method,
    required int status,
    required Headers headers,
  }) {
    if (method.toUpperCase() == 'HEAD' || status == 204 || status == 304 || (status >= 100 && status < 200)) {
      return 0;
    }
    final encoding = headers.first('content-encoding')?.trim().toLowerCase();
    if (encoding != null && encoding.isNotEmpty && encoding != 'identity') return null;
    return announced;
  }

  /// The status and the headers as a [Response] that has no body.
  ///
  /// Use it to check the reply before you read the body, for example with
  /// `head.rest.assertHeader`.
  Response get head => adoptResponse(status: status, reason: reason, headers: headers, bytes: const []);

  /// Checks that the status code is equal to [expected].
  ///
  /// If the status is different, this method discards the body and returns
  /// a [StatusFailure].
  Future<Result<StreamedResponse>> assertStatus(int expected) => _check(status == expected, '<$expected>');

  /// Checks that the status code is from 200 to 299.
  ///
  /// If the status is different, this method discards the body and returns
  /// a [StatusFailure].
  Future<Result<StreamedResponse>> assertSuccess() => _check(status >= 200 && status < 300, 'a status from 200 to 299');

  /// Reads the full body and returns a [Response].
  ///
  /// Returns the failure of the transfer if the body stream fails. If
  /// [maxBytes] is not `null` and the body has more bytes, this method stops
  /// the transfer and returns a [BodyTooLargeFailure]. Use it for a server
  /// that you do not trust, so that a large body does not fill the memory.
  Future<Result<Response>> read({int? maxBytes}) async {
    final limit = maxBytes;
    if (limit != null && (length ?? 0) > limit) {
      await discard();
      return Err(BodyTooLargeFailure(limit));
    }
    final bytes = BytesBuilder(copy: false);
    final result = await _consume((chunk) {
      bytes.add(chunk);
      if (limit != null && bytes.length > limit) throw BodyTooLargeFailure(limit);
    });
    return result.map(
      (_) => adoptResponse(
        status: status,
        reason: reason,
        headers: headers,
        bytes: bytes.takeBytes().asUnmodifiableView(),
      ),
    );
  }

  /// Writes the body to [sink], and closes the sink.
  ///
  /// Returns the number of bytes, or the failure of the transfer. An error
  /// of the [sink] gives a [SinkFailure], which is not retryable. For a
  /// file, use `saveTo` from `package:treble/io.dart`.
  ///
  /// The sink also receives the error of a failed transfer. Some sinks, for
  /// example a `StreamController`, keep that error and complete the
  /// transfer. This method still returns the failure of the transfer.
  Future<Result<int>> pipe(StreamConsumer<List<int>> sink) async {
    var count = 0;
    // The first error of the body. A sink can keep an error and not report
    // it. Thus record it here.
    HttpFailure? failed;
    final counted = body.transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, out) {
          count += chunk.length;
          out.add(chunk);
        },
        handleError: (error, stack, out) {
          failed ??= error is HttpFailure ? error : ConnectionFailure('The body cannot be read.', cause: error);
          out.addError(error, stack);
        },
      ),
    );
    try {
      await sink.addStream(counted);
      await sink.close();
      if (failed case final failure?) return Err(failure);
      return Ok(count);
    } on StateError catch (error) {
      await _release(sink);
      if (failed case final failure?) return Err(failure);
      return Err(_readBefore(error) ? _readTwice : SinkFailure('The body cannot be written.', cause: error));
    } on HttpFailure catch (failure) {
      // The transport gives each failure of the body as an HttpFailure.
      await _release(sink);
      return Err(failed ?? failure);
    } on Object catch (error) {
      await _release(sink);
      if (failed case final failure?) return Err(failure);
      return Err(SinkFailure('The body cannot be written.', cause: error));
    }
  }

  /// Stops the transfer of the body and releases the connection.
  ///
  /// The method starts the cancel of the body. It does not wait until the
  /// cancel is complete. If the body has no work to do when it stops, its
  /// `cancel` gives a completed future of the root zone. A test zone, for
  /// example the zone of `fakeAsync`, does not run the callbacks of that
  /// future. The transports release the connection when the cancel starts.
  Future<void> discard() async {
    try {
      unawaited(body.listen(null, cancelOnError: true).cancel().catchError((Object _) {}));
    } on Object {
      // The body was read before. No action.
    }
  }

  Future<Result<void>> _consume(void Function(List<int> chunk) add) async {
    try {
      await body.forEach(add);
      return const Ok(null);
    } on StateError catch (error) {
      return Err(_readBefore(error) ? _readTwice : ConnectionFailure('The body cannot be read.', cause: error));
    } on HttpFailure catch (failure) {
      return Err(failure);
    } on Object catch (error) {
      return Err(ConnectionFailure('The body cannot be read.', cause: error));
    }
  }

  Future<Result<StreamedResponse>> _check(bool valid, String expected) async {
    if (valid) return Ok(this);
    await discard();
    return Err(StatusFailure(response: head, expected: expected));
  }

  static const InvalidRequestFailure _readTwice = InvalidRequestFailure(
    'The body was read before. Read the body of a StreamedResponse one time only.',
  );

  /// Whether [error] is the error of a second listener of a single-subscription stream.
  static bool _readBefore(StateError error) => error.message.contains('already been listened');

  /// Closes [sink] after a failure, and discards the body.
  ///
  /// A sink can fail before it reads the body, for example if a file cannot
  /// open. Then the body must be discarded to release the connection.
  Future<void> _release(StreamConsumer<List<int>> sink) async {
    await _close(sink);
    await discard();
  }

  static Future<void> _close(StreamConsumer<List<int>> sink) async {
    try {
      await sink.close();
    } on Object {
      // The sink failed before. No action.
    }
  }

  @override
  String toString() => 'StreamedResponse($status $reason)';
}
