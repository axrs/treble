import 'dart:async';

import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that returns a fixed [response], or the result of a [handler],
/// and does not use the network.
///
/// Use `MkWire` to give different answers in sequence and to record the
/// requests.
///
/// ```dart
/// final wire = FakeWire.handler(
///   (request) => switch (request.uri.path) {
///     '/users/7' => Ok(DefaultResponse.text(status: 200, body: '{"id": 7}')),
///     _ => Ok(DefaultResponse(status: 404)),
///   },
/// );
/// ```
final class FakeWire implements NamedWire {
  /// Creates a wire that returns [response] for each request.
  const FakeWire({Response? response}) : _response = response, handler = null;

  /// Creates a wire that returns the result of [handler] for each request.
  ///
  /// The [handler] can return a failure, for example a [TimeoutFailure], to
  /// test the failure pathways of your code.
  const FakeWire.handler(FutureOr<Result<Response>> Function(Request request) this.handler) : _response = null;

  static final Response _ok = DefaultResponse(status: 200);

  final Response? _response;

  /// The response that the wire returns if [handler] is `null`.
  ///
  /// The default is a response with status 200 and no body.
  Response get response => _response ?? _ok;

  /// The function that gives the result for each request, or `null`.
  final FutureOr<Result<Response>> Function(Request request)? handler;

  /// Returns a copy that returns a different [response].
  ///
  /// The copy of a wire with a [handler] does not use the handler. If
  /// [response] is `null`, this method returns this wire, with its handler.
  FakeWire copyWith({Response? response}) => response == null ? this : FakeWire(response: response);

  @override
  String get name => 'FakeWire';

  @override
  Future<Result<Response>> send(Request request) async {
    if (request.cancelToken?.isCancelled ?? false) {
      return const Err(CancelledFailure());
    }
    final handler = this.handler;
    return handler == null ? Ok(response) : handler(request);
  }
}
