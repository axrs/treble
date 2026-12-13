import 'dart:async';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that refuses a response body that has more than [maxBytes]
/// bytes.
///
/// A server that you do not trust can send a very large body. Without a
/// limit, [Wire.send] keeps the full body in memory. This wire stops the
/// transfer at the limit and gives a [BodyTooLargeFailure].
///
/// If the `Content-Length` of the reply is more than the limit, the wire
/// does not read the body. For a stream (see `Request.stream`), the body
/// stream gives a [BodyTooLargeFailure] as an error event at the limit.
///
/// The wire can stop a transfer only if the wire that it wraps gives a
/// stream (see [StreamWire]). A caching wire, for example `CachingWire`,
/// reads the full body first. Thus add this wire before each caching wire.
/// Then the caching wire wraps this wire, and the limit applies before the
/// body is in memory.
///
/// ```dart
/// final api = Api(base: home, wire: const HttpWire())
///     .through(BodyLimitWire.decorator(maxBytes: 10 * 1024 * 1024));
/// ```
final class BodyLimitWire implements NamedWire, StreamWire {
  /// Creates a wire that sends through [origin] with a limit of [maxBytes].
  const BodyLimitWire(this.origin, {required this.maxBytes});

  /// Returns a [WireDecorator] that makes a [BodyLimitWire] with a limit of
  /// [maxBytes].
  static WireDecorator decorator({required int maxBytes}) =>
      (origin) => BodyLimitWire(origin, maxBytes: maxBytes);

  /// The wire that receives the request.
  final Wire origin;

  /// The maximum number of bytes of a response body.
  final int maxBytes;

  @override
  String get name => 'BodyLimitWire';

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read(maxBytes: maxBytes));

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    final result = await origin.streamOrSend(request);
    switch (result) {
      case Err():
        return result;
      case Ok(:final value):
        if ((value.length ?? 0) > maxBytes) {
          await value.discard();
          return Err(BodyTooLargeFailure(maxBytes));
        }
        return Ok(
          StreamedResponse(
            status: value.status,
            reason: value.reason,
            headers: value.headers,
            length: value.length,
            body: _limit(value.body, maxBytes),
          ),
        );
    }
  }

  static Stream<List<int>> _limit(Stream<List<int>> body, int maxBytes) {
    StreamSubscription<List<int>>? subscription;
    var count = 0;
    var closed = false;
    late final StreamController<List<int>> out;
    out = StreamController<List<int>>(
      onListen: () {
        subscription = body.listen(
          (chunk) {
            if (closed) return;
            count += chunk.length;
            if (count > maxBytes) {
              closed = true;
              out.addError(BodyTooLargeFailure(maxBytes));
              unawaited(out.close());
              unawaited(subscription?.cancel());
              subscription = null;
              return;
            }
            out.add(chunk);
          },
          onError: (Object error, StackTrace stack) {
            if (!closed) out.addError(error, stack);
          },
          onDone: () {
            // The source is at its end. Do not cancel it in `onCancel`. A
            // subscription at its end gives a completed future of the root
            // zone. A test zone, for example the zone of `fakeAsync`, does not
            // run the callbacks of that future.
            subscription = null;
            if (closed) return;
            closed = true;
            unawaited(out.close());
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () => subscription?.cancel(),
    );
    return out.stream;
  }
}
