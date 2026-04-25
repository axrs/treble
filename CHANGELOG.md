## Unreleased

- Internal: Add the repository, the `.gitignore`, and the MIT licence.
- Internal: Add the pubspec and the analysis options.
- Internal: Add the README with the aims of the project.
- Internal: Add the `treble` library.
- Add `HttpMethod`, the method of a request, with a constant for each standard method.
- Internal: Test `HttpMethod`.
- Add `Headers`, an immutable set of headers. A name can have more than one
  value, and the comparison of names ignores letter case.
- Internal: Test `Headers`.
- Add `CancelToken`, which stops a request. `onCancel` adds a callback and
  gives a function that removes it.
- Internal: Test `CancelToken`.
- Add `RequestUri`, an extension on `Uri` that adds query parameters and
  path segments, and changes the port and the user information.
- Internal: Test `RequestUri`.
- Add `HttpFailure`, the open base class of a failure, with
  `ConnectionFailure`, `TimeoutFailure`, `CancelledFailure`,
  `UnexpectedFailure`, `BodyTooLargeFailure`, `SinkFailure`, `AuthFailure`,
  `InvalidRequestFailure`, and `DecodeFailure`.
- Add `Result`, a sealed type with `Ok` for a value and `Err` for an
  `HttpFailure`. It has `fold`, `map`, `flatMap`, `andThen`, `recover`, and
  `valueOr`.
- Internal: Test `Result`.
- Add `FutureResult`, an extension on `Future<Result>` that chains the
  operations of `Result` without an inner `await`.
- Internal: Test `FutureResult`.
