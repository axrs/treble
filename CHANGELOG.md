## Unreleased

- Internal: Add the `matcher` dependency for the mock conditions.
- Add `MkAnswer` in `mock.dart`, an immutable answer of a mock with a
  status, a reason, headers, and a body. `text` and `json` make an answer
  from text or a JSON value.
- Internal: Test that the body of `MkAnswer` cannot change.
- Add `MkQuery` in `mock.dart`, an immutable record of a request that a
  mock received, with its method, URI, headers, and body.
- Internal: Test that the body of `MkQuery` cannot change.
- Add `MkAnswers` and `MkContainer`, the interfaces of a mock that gives
  prepared answers and records the requests, and `UnusedAnswersFailure`.
- Internal: Add `MkQueue`, the shared list of answers and queries of each
  mock.
- Add the mock matchers: `hasMethod`, `hasPath`, `hasRoute`, `hasQuery`,
  `hasHeader`, `hasBody`, `hasBodyBytes`, `hasJson`, `answerHasBody`,
  `answerHasHeader`, and `allAnswersUsed`.
- Internal: Test `hasJson` and `hasRoute`.
- Add `MkWire`, a transport for unit tests that gives prepared answers and
  records the requests with no network. It decompresses a gzip answer, as a
  client does. `describe`, `debugPrint`, `verboseLog`, and `verifyAllUsed`
  show the state of a scenario.
- Internal: Test `MkWire` and `FakeWire.handler`.
- Internal: Describe `MkWire`, the scenario report, and the verbose log in
  the README.

## 0.0.4

- Add `Request`, an immutable request with a URI, a method, headers, a
  body, a cancel token, and a wire. `through` adds a wire, `validate`
  checks the request, and `fetch` sends it and does not throw.
- Add `Wire`, the interface of a channel that sends a `Request`, and
  `WireDecorator`, a function that wraps a wire in a new wire.
- Add `FakeWire` in `mock.dart`, a wire that gives a fixed response, or
  the result of a handler, with no network.
- Add `StreamWire`, a wire that also gives the body as a stream, and
  `Request.stream`, which gives the reply when its headers arrive. A wire
  that is not a `StreamWire` reads the full body first.
- Add `Timeouts` with a `connect` limit and a `read` limit for the full
  response, and `Request.timeouts`.
- Add `Api`, which makes requests from a base address, common headers,
  time limits, and wires. `get`, `post`, `put`, `patch`, `delete`, `send`,
  and `stream` send a request to a path with a query.

## 0.0.3

- Add `RequestBody`, the open base class of the body of a request, and
  `EncodedBody`, the bytes or the stream that a wire sends, with a content
  type, a content encoding, and a length.
- Add `EmptyBody`, `TextBody` with UTF-8 text, and `BytesBody`, which keeps
  a copy of its bytes that cannot change.
- Add `JsonBody`, which encodes a value as JSON. It keeps a copy of each
  `Map` and `List` that cannot change. A value that JSON cannot encode
  gives an `InvalidRequestFailure`.
- Add `FormBody`, which encodes fields as
  `application/x-www-form-urlencoded`. `param` gives a copy with one more
  value.
- Add `MultipartBody`, which encodes `FieldPart` and `FilePart` parts as
  `multipart/form-data` with a new random boundary each time. A `FilePart`
  with a media type that is not valid gives an `InvalidRequestFailure`.
- Add `StreamBody`, which sends a stream of bytes with an optional length.
  A wire cannot send it again, so it is not `repeatable`.
- Add `GzipBody`, which compresses a different body with gzip and keeps
  its content type. Only a platform with `dart:io` can compress data.
- Add `StreamedResponse`, a response with a body that arrives as a stream.
  `read`, `pipe`, and `discard` return a `Result`. `assertStatus` and
  `assertSuccess` discard the body of a wrong status.

## 0.0.2

- Add `Response`, the interface of the reply of a server: the status, the
  reason, the headers, the bytes, and the text of the body.
- Add `DefaultResponse`, an immutable `Response` that keeps a copy of its
  bytes that cannot change. The charset of the `Content-Type` header
  selects the decoder of `text`. The default is UTF-8.
- Add `StatusClass`, the class of a status code, and `ResponseStatus`, an
  extension that gives `statusClass`, `isSuccess`, `isClientError`, and
  `isServerError` of a `Response`.
- Add `AssertionFailure`, a failure because a response did not agree with
  an assertion, and `StatusFailure`, a failure because the status of a
  response was not an expected status.

## 0.0.1

- Add `HttpMethod`, the method of a request, with a constant for each
  standard method.
- Add `Headers`, an immutable set of headers. A name can have more than one
  value, and the comparison of names ignores letter case.
- Add `CancelToken`, which stops a request. `onCancel` adds a callback and
  gives a function that removes it.
- Add `RequestUri`, an extension on `Uri` that adds query parameters and
  path segments, and changes the port and the user information.
- Add `HttpFailure`, the open base class of a failure, with
  `ConnectionFailure`, `TimeoutFailure`, `CancelledFailure`,
  `UnexpectedFailure`, `BodyTooLargeFailure`, `SinkFailure`, `AuthFailure`,
  `InvalidRequestFailure`, and `DecodeFailure`.
- Add `Result`, a sealed type with `Ok` for a value and `Err` for an
  `HttpFailure`. It has `fold`, `map`, `flatMap`, `andThen`, `recover`, and
  `valueOr`.
- Add `FutureResult`, an extension on `Future<Result>` that chains the
  operations of `Result` without an inner `await`.
