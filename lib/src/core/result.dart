import 'dart:async';

import 'http_failure.dart';

/// The result of an operation that can fail.
///
/// A result is an [Ok] with a value or an [Err] with an [HttpFailure].
/// Treble returns a result where other libraries throw an exception.
///
/// ```dart
/// final message = switch (result) {
///   Ok(:final value) => 'Status: ${value.status}',
///   Err(:final failure) => failure.message,
/// };
/// ```
sealed class Result<T> {
  /// Creates a result.
  const Result();

  /// Calls [ok] with the value or [err] with the failure.
  ///
  /// Returns the value that the called function returns.
  R fold<R>({
    required R Function(T value) ok,
    required R Function(HttpFailure failure) err,
  });

  /// Changes the value of an [Ok] with [f].
  ///
  /// An [Err] keeps its failure.
  Result<R> map<R>(R Function(T value) f);

  /// Starts the next operation [f] with the value of an [Ok].
  ///
  /// An [Err] keeps its failure and does not call [f].
  Future<Result<R>> flatMap<R>(FutureOr<Result<R>> Function(T value) f);

  /// Starts the next synchronous operation [f] with the value of an [Ok].
  ///
  /// An [Err] keeps its failure and does not call [f]. Use [flatMap] if [f]
  /// is asynchronous.
  Result<R> andThen<R>(Result<R> Function(T value) f);

  /// Starts the operation [f] with the failure of an [Err].
  ///
  /// Use it to change an expected failure into a value, for example a
  /// `StatusFailure` with the status 409. An [Ok] keeps its value and does
  /// not call [f].
  ///
  /// ```dart
  /// final user = await created.recover((failure) => switch (failure) {
  ///   StatusFailure(status: 409) => findExisting(),
  ///   _ => Err(failure),
  /// });
  /// ```
  Future<Result<T>> recover(FutureOr<Result<T>> Function(HttpFailure failure) f);

  /// The value of an [Ok], or `null` for an [Err].
  T? get valueOrNull;

  /// The failure of an [Err], or `null` for an [Ok].
  HttpFailure? get failureOrNull;

  /// Whether this result is an [Ok].
  bool get isOk => this is Ok<T>;

  /// Whether this result is an [Err].
  bool get isErr => this is Err<T>;

  /// The value of an [Ok], or [fallback] for an [Err].
  ///
  /// Use it when a value of `null` is a correct value of [T], or to give a
  /// default value.
  ///
  /// ```dart
  /// final count = result.map((r) => r.status).valueOr(0);
  /// ```
  T valueOr(T fallback) => switch (this) {
    Ok(:final value) => value,
    Err() => fallback,
  };
}

/// A [Result] that has a value.
final class Ok<T> extends Result<T> {
  /// Creates a result with [value].
  const Ok(this.value);

  /// The value of the operation.
  final T value;

  @override
  R fold<R>({
    required R Function(T value) ok,
    required R Function(HttpFailure failure) err,
  }) => ok(value);

  @override
  Result<R> map<R>(R Function(T value) f) => Ok(f(value));

  @override
  Future<Result<R>> flatMap<R>(FutureOr<Result<R>> Function(T value) f) async =>
      f(value);

  @override
  Result<R> andThen<R>(Result<R> Function(T value) f) => f(value);

  @override
  Future<Result<T>> recover(FutureOr<Result<T>> Function(HttpFailure failure) f) async => this;

  @override
  T? get valueOrNull => value;

  @override
  HttpFailure? get failureOrNull => null;

  @override
  String toString() => 'Ok($value)';
}

/// A [Result] that has a failure.
final class Err<T> extends Result<T> {
  /// Creates a result with [failure].
  const Err(this.failure);

  /// The cause of the failed operation.
  final HttpFailure failure;

  @override
  R fold<R>({
    required R Function(T value) ok,
    required R Function(HttpFailure failure) err,
  }) => err(failure);

  @override
  Result<R> map<R>(R Function(T value) f) => Err(failure);

  @override
  Future<Result<R>> flatMap<R>(FutureOr<Result<R>> Function(T value) f) async =>
      Err(failure);

  @override
  Result<R> andThen<R>(Result<R> Function(T value) f) => Err(failure);

  @override
  Future<Result<T>> recover(FutureOr<Result<T>> Function(HttpFailure failure) f) async => f(failure);

  @override
  T? get valueOrNull => null;

  @override
  HttpFailure? get failureOrNull => failure;

  @override
  String toString() => 'Err($failure)';
}
