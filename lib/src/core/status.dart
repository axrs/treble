import 'response.dart';

/// The class of an HTTP status code, from its first digit.
///
/// Use it in a `switch` to select a pathway for a range of statuses.
///
/// ```dart
/// final text = switch (response) {
///   Response(status: 409) => 'Conflict',
///   Response(statusClass: StatusClass.clientError) => 'Client error',
///   _ => 'Other',
/// };
/// ```
enum StatusClass {
  /// A status from 100 to 199.
  informational,

  /// A status from 200 to 299.
  success,

  /// A status from 300 to 399.
  redirection,

  /// A status from 400 to 499.
  clientError,

  /// A status from 500 to 599.
  serverError,

  /// A status that is less than 100 or more than 599.
  unknown;

  /// Returns the class of [status].
  static StatusClass of(int status) => switch (status) {
    >= 100 && < 200 => informational,
    >= 200 && < 300 => success,
    >= 300 && < 400 => redirection,
    >= 400 && < 500 => clientError,
    >= 500 && < 600 => serverError,
    _ => unknown,
  };
}

/// The status getters of a [Response].
///
/// A `switch` can read these getters in an object pattern, for example
/// `Response(statusClass: StatusClass.serverError)`.
extension ResponseStatus on Response {
  /// The class of the status code.
  StatusClass get statusClass => StatusClass.of(status);

  /// Whether the status is from 200 to 299.
  bool get isSuccess => statusClass == StatusClass.success;

  /// Whether the status is from 400 to 499.
  bool get isClientError => statusClass == StatusClass.clientError;

  /// Whether the status is from 500 to 599.
  bool get isServerError => statusClass == StatusClass.serverError;
}
