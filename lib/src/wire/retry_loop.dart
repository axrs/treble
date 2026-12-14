import '../core/http_failure.dart';
import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import 'pause.dart';

/// Sends [request] through [call], and sends it again while [retryWhen]
/// gives `true`.
///
/// The loop sends a maximum of [attempts] times. It does not send again if
/// the body is not repeatable. After the failed attempt number `n`, the
/// loop waits for `wait(n)`. The first attempt has the number 1.
///
/// The [head] function gives the response that [retryWhen] receives. The
/// [release] function frees a reply that the loop does not return. A
/// cancelled request stops the wait and gives a [CancelledFailure]. If
/// [retryWhen] throws, the loop gives an [UnexpectedFailure].
Future<Result<T>> retryLoop<T>({
  required Request request,
  required int attempts,
  required Future<Result<T>> Function(Request request) call,
  required Response Function(T value) head,
  required Future<void> Function(T value) release,
  required bool Function(Result<Response> result) retryWhen,
  required Duration Function(int attempt) wait,
}) async {
  for (var attempt = 1; ; attempt++) {
    final result = await call(request);
    if (attempt >= attempts || !request.body.repeatable) return result;
    final bool again;
    try {
      again = retryWhen(result.map(head));
    } on Object catch (error) {
      // A wire must not throw. Release the reply, so that its connection
      // does not stay open, and report the defect.
      if (result case Ok(:final value)) await release(value);
      return Err(UnexpectedFailure('The retryWhen function threw an error.', cause: error));
    }
    if (!again) return result;
    if (result case Ok(:final value)) await release(value);
    if (!await pause(wait(attempt), request.cancelToken)) {
      return const Err(CancelledFailure());
    }
  }
}
