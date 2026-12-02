import 'package:matcher/matcher.dart';

import '../core/http_failure.dart';
import '../core/result.dart';
import '../core/status.dart';
import 'response_view.dart';

/// A function that changes a [RestResponse] into a result.
typedef StatusHandler<T> = Result<T> Function(RestResponse response);

/// A view of a response that checks the status, the headers, and the body.
///
/// Each check returns this view, or an [AssertionFailure] that contains the
/// response. A status check returns a [StatusFailure].
///
/// ```dart
/// final checked = response.rest.assertStatus(200);
/// ```
final class RestResponse extends ResponseView {
  /// Creates a view of the `origin` response.
  const RestResponse(super.origin);

  /// Checks that the status code is equal to [status].
  ///
  /// Returns a [StatusFailure] if the status is different.
  Result<RestResponse> assertStatus(int status) => assertStatusThat(equals(status));

  /// Checks that the status code is one of [statuses].
  ///
  /// Returns a [StatusFailure] if the status is not in [statuses].
  Result<RestResponse> assertStatusIn(Set<int> statuses) => assertStatusThat(isIn(statuses));

  /// Checks that the status code matches [matcher].
  ///
  /// Returns a [StatusFailure] if the status does not match.
  ///
  /// ```dart
  /// final checked = response.rest.assertStatusThat(inInclusiveRange(200, 299));
  /// ```
  Result<RestResponse> assertStatusThat(Matcher matcher) {
    if (matcher.matches(status, <Object?, Object?>{})) return Ok(this);
    return Err(StatusFailure(response: this, expected: matcher.describe(StringDescription()).toString()));
  }

  /// Checks that the status code is from 200 to 299.
  ///
  /// Returns a [StatusFailure] if the status is not a success.
  Result<RestResponse> assertSuccess() =>
      isSuccess ? Ok(this) : Err(StatusFailure(response: this, expected: 'a status from 200 to 299'));

  /// Selects a handler for the status code and returns its result.
  ///
  /// The method tries the handler in [statuses] for the status code. Then it
  /// tries the handler in [classes] for the [StatusClass]. Then it tries
  /// [otherwise]. If no handler matches, it returns a [StatusFailure].
  ///
  /// If the handler throws, this method returns an [UnexpectedFailure]. The
  /// error is its cause. This method does not throw.
  ///
  /// ```dart
  /// final outcome = response.rest.dispatch<CreateOutcome>(
  ///   statuses: {
  ///     201: (r) => r.json.decode(User.fromJson).map(Created.new),
  ///     409: (r) => Ok(Conflict(r.text.valueOr(''))),
  ///   },
  /// );
  /// ```
  ///
  /// Use a `switch` on the response if you need guards or ranges that a
  /// [StatusClass] does not cover.
  Result<T> dispatch<T>({
    Map<int, StatusHandler<T>> statuses = const {},
    Map<StatusClass, StatusHandler<T>> classes = const {},
    StatusHandler<T>? otherwise,
  }) {
    final handler = statuses[status] ?? classes[statusClass] ?? otherwise;
    if (handler != null) {
      try {
        return handler(this);
      } on Object catch (error) {
        return Err(UnexpectedFailure('The handler of the status $status threw an error.', cause: error));
      }
    }
    final expected = [
      ...statuses.keys.map((s) => '<$s>'),
      ...classes.keys.map((c) => c.name),
    ];
    return Err(StatusFailure(response: this, expected: expected.isEmpty ? 'no status' : expected.join(' or ')));
  }

  /// Checks that the body text matches [matcher].
  ///
  /// Returns a [DecodeFailure] if the body is not valid UTF-8.
  Result<RestResponse> assertBody(Matcher matcher) => switch (text) {
    Ok(:final value) => _check(value, matcher, 'body'),
    Err(:final failure) => Err(failure),
  };

  /// Checks that the list of values of the header [name] matches [matcher].
  Result<RestResponse> assertHeader(String name, Matcher matcher) =>
      _check(headers.values(name), matcher, 'header "$name"');

  /// Checks that the body bytes match [matcher].
  Result<RestResponse> assertBinary(Matcher matcher) => _check(bytes, matcher, 'binary body');

  Result<RestResponse> _check(Object? actual, Matcher matcher, String what) {
    if (matcher.matches(actual, <Object?, Object?>{})) return Ok(this);
    final expected = matcher.describe(StringDescription());
    return Err(
      AssertionFailure(
        'The $what is not correct. Expected: $expected.',
        response: this,
      ),
    );
  }
}
