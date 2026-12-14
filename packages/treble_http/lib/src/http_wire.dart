import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:treble/treble.dart';
import 'package:treble/wires.dart' show HttpsOnlyWire;

import 'abortable_client.dart';
import 'body_encoder.dart';
import 'idle_limit.dart';
import 'own_client.dart';

/// A [Wire] that sends requests with a `package:http` client.
///
/// If [client] is `null`, the wire creates an [AbortableClient] for each
/// request and closes it after it reads the response. If you supply a
/// [client], you own it. The wire does not close it. Inside a `PinnedWire`,
/// a wire with no client always creates a `dart:io` client, also if
/// `http.runWithClient` selects a different client. Only a `dart:io` client
/// gets the pins.
///
/// The cancel token and the limits of [Timeouts] abort the request through
/// [http.Abortable]. An [AbortableClient] always stops its network activity.
///
/// - [Timeouts.connect] applies only if [client] is `null`. Then the wire
///   creates its client with this limit, on a platform with `dart:io`. For a
///   client that you supply, set the limit on the client, for example with
///   `pooledClient(connectTimeout: ...)`.
/// - [Timeouts.socket] starts when the client starts to send the request
///   body. The wire watches each part of the body that the client takes, the
///   response headers, and each part of the response body.
/// - [Timeouts.request] applies to the full request, also to the body.
///
/// The wire implements [StreamWire]. Thus `Request.stream` gives the body
/// as the server sends it.
///
/// A header that the server sends on more than one line has one value. The
/// `IOClient` of `package:http` joins the lines with `,`, with no space. The
/// other transports join them with `, `. Each `Set-Cookie` value stays apart.
final class HttpWire implements NamedWire, StreamWire {
  /// Creates a wire that uses [client].
  ///
  /// The [client] must be an [AbortableClient]. Thus a cancel stops the
  /// network activity.
  const HttpWire({AbortableClient? this.client, this.followRedirects = false}) : abortable = true;

  /// Creates a wire that uses a [client] that can ignore an abort.
  ///
  /// Use it for a client that is not an [AbortableClient]. Examples are a
  /// test client and a client for one platform.
  ///
  /// If the client ignores [http.Abortable], a cancel or a time limit
  /// does not stop the request. The wire returns the failure immediately,
  /// but the client continues to send the request and to receive the
  /// response. The server can complete the request.
  const HttpWire.unchecked({required http.Client this.client, this.followRedirects = false}) : abortable = false;

  /// The client that sends the requests, or `null`.
  final http.Client? client;

  /// Whether the [client] always stops its network activity after an abort.
  ///
  /// This value is `false` for a wire from [HttpWire.unchecked].
  final bool abortable;

  /// Whether the client follows redirects automatically.
  ///
  /// The default is `false`. On a redirect to a different server, the client
  /// of the platform keeps some credential headers. For example, it keeps
  /// `X-Api-Key`. Use `AutoRedirectingWire` in place of this option. That
  /// wire removes the credentials. Also, the token wires see each redirect.
  ///
  /// The wire does not see a redirect that the client follows. Thus
  /// `Timeouts.socket` and `Timeouts.request` include all redirects, also if
  /// the server replies at once each time. Each redirect of
  /// `AutoRedirectingWire` starts new limits.
  ///
  /// The client also follows a redirect from `https` to `http`, which
  /// `HttpsOnlyWire` and `PinnedWire` cannot see. Thus inside these wires
  /// (see [HttpsOnlyWire.isActive]), a wire with this option gives an
  /// [InvalidRequestFailure] and sends nothing.
  final bool followRedirects;

  @override
  String get name => 'HttpWire';

  @override
  Future<Result<Response>> send(Request request) => stream(request).flatMap((reply) => reply.read());

  @override
  Future<Result<StreamedResponse>> stream(Request request) async {
    final token = request.cancelToken;
    if (token?.isCancelled ?? false) return const Err(CancelledFailure());
    // Check the limits before the timers start and the client opens.
    if (request.validate() case Err(:final failure)) return Err(failure);
    if (followRedirects && HttpsOnlyWire.isActive) return const Err(_redirectsRefused);
    final abort = Completer<void>();
    _Signal? signal;
    var finished = false;
    void fire(_Signal source) {
      if (finished || signal != null) return;
      signal = source;
      abort.complete();
    }

    Future<T> race<T>(Future<T> work) => Future.any([work, abort.future.then<T>((_) => throw const _Aborted())]);

    final limits = request.timeouts;
    final total = limits.request;
    final timer = total == null ? null : Timer(total, () => fire(_Signal.request));
    final quiet = limits.socket;
    final idle = quiet == null ? null : IdleLimit(quiet, () => fire(_Signal.socket));
    final stopListening = token?.onCancel(() => fire(_Signal.cancel));
    // A reply can arrive before the client sends all of the body. After the
    // reply, only the reads of your code start the idle time again.
    var replied = false;
    final encoded = encodeRequest(
      request,
      abortTrigger: abort.future,
      followRedirects: followRedirects,
      onProgress: idle == null
          ? null
          : () {
              if (!replied) idle.touch();
            },
    );
    final active = client ?? ownClient(limits.connect);
    void cleanup() {
      if (finished) return;
      finished = true;
      timer?.cancel();
      idle?.stop();
      stopListening?.call();
      if (client == null) active.close();
    }

    var handedOff = false;
    try {
      switch (encoded) {
        case Err(:final failure):
          return Err(failure);
        case Ok(:final value):
          final sending = active.send(value);
          final http.StreamedResponse reply;
          try {
            reply = await race(sending);
          } on _Aborted {
            // A client that ignores the abort can still give the reply
            // later. Stop its body, so that the connection is released.
            unawaited(
              sending.then<void>(
                (arrived) => arrived.stream.listen(null, cancelOnError: true).cancel().catchError((Object _) {}),
                onError: (Object _) {},
              ),
            );
            rethrow;
          }
          // The idle time of the body starts when your code reads it.
          replied = true;
          idle?.stop();
          handedOff = true;
          final headers = _headers(reply);
          return Ok(
            StreamedResponse(
              status: reply.statusCode,
              reason: reply.reasonPhrase ?? '',
              headers: headers,
              length: StreamedResponse.bodyLength(
                announced: reply.contentLength,
                method: request.method.value,
                status: reply.statusCode,
                headers: headers,
              ),
              body: _guard(reply.stream, abort.future, () => signal, cleanup, idle),
            ),
          );
      }
    } on Object catch (error) {
      return Err(_failure(error, signal));
    } finally {
      if (!handedOff) cleanup();
    }
  }
}

/// Returns a stream of the bytes of [source] that obeys the abort.
///
/// The stream changes each error into an [HttpFailure]. If [abort]
/// completes, the stream gives a failure and closes. The function calls
/// [cleanup] one time, when the stream closes or the listener cancels it.
/// The [idle] time runs only while the listener waits for a part.
Stream<List<int>> _guard(
  Stream<List<int>> source,
  Future<void> abort,
  _Signal? Function() signal,
  void Function() cleanup,
  IdleLimit? idle,
) {
  StreamSubscription<List<int>>? subscription;
  var closed = false;
  var waiting = false;
  late final StreamController<List<int>> out;
  void finish([HttpFailure? failure]) {
    // The source is at its end, it has a failure, or it was cancelled. Do not
    // cancel it again in `onCancel`. A subscription at its end gives a
    // completed future of the root zone. A test zone, for example the zone of
    // `fakeAsync`, does not run the callbacks of that future.
    subscription = null;
    if (closed) return;
    closed = true;
    if (failure != null) out.addError(failure);
    unawaited(out.close());
    cleanup();
  }

  out = StreamController<List<int>>(
    onListen: () {
      if (closed) return;
      waiting = true;
      idle?.touch();
      subscription = source.listen(
        (part) {
          if (waiting) idle?.touch();
          out.add(part);
        },
        onError: (Object error) => finish(_failure(error, signal())),
        onDone: finish,
        cancelOnError: true,
      );
    },
    onPause: () {
      waiting = false;
      idle?.stop();
      subscription?.pause();
    },
    onResume: () {
      waiting = true;
      idle?.touch();
      subscription?.resume();
    },
    onCancel: () {
      if (!closed) {
        closed = true;
        cleanup();
      }
      return subscription?.cancel();
    },
  );
  unawaited(
    abort.then((_) {
      if (closed) return;
      final active = subscription;
      finish(_failure(const _Aborted(), signal()));
      unawaited(active?.cancel());
    }),
  );
  return out.stream;
}

/// Reads the headers of [reply].
///
/// The client joins the values of one name with a comma. This function
/// divides only `Set-Cookie` again, because other values, such as dates,
/// contain commas.
Headers _headers(http.BaseResponse reply) => Headers.of({
  for (final MapEntry(:key, :value) in reply.headers.entries)
    key: key.toLowerCase() == 'set-cookie' ? reply.headersSplitValues[key] ?? [value] : value,
});

/// The failure of a transport with `followRedirects: true` inside an
/// `HttpsOnlyWire` or a `PinnedWire`.
const InvalidRequestFailure _redirectsRefused = InvalidRequestFailure(
  'The client cannot follow redirects by itself inside HttpsOnlyWire or PinnedWire, because these wires cannot '
  'check a redirect from https to http. Use AutoRedirectingWire in place of followRedirects.',
);

enum _Signal { cancel, request, socket }

final class _Aborted implements Exception {
  const _Aborted();
}

HttpFailure _failure(Object error, _Signal? signal) => switch (error) {
  _Aborted() || http.RequestAbortedException() => switch (signal) {
    _Signal.request => const TimeoutFailure('The request time was too long.'),
    _Signal.socket => const TimeoutFailure('The connection had no data for too long.'),
    _Signal.cancel || null => const CancelledFailure(),
  },
  TimeoutException() => TimeoutFailure(
    'The request time was too long.',
    cause: error,
  ),
  http.ClientException(:final message) when message.toLowerCase().contains('timed out') => TimeoutFailure(
    message,
    cause: error,
  ),
  http.ClientException(:final message) => ConnectionFailure(
    message,
    cause: error,
  ),
  _ => ConnectionFailure('$error', cause: error),
};
