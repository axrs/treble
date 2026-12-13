## Unreleased

- Add: `Extras`, a set of typed values that a request carries to its
  wires. `Request.extras`, `Api.extras`, and an `extras` argument on each
  `Api` method. A call extra replaces the `Api` extra of the same key.
- Add: `Trace`, `Span`, and `traceKey`. A trace records the time of each
  wire of a request. `Trace.onSpan` receives each span when it ends. A
  request without a trace records nothing.
- Add: `NamedWire`. Each built-in wire has a stable name in a trace.
- Add: `LogPolicy`, `LogMode`, and `logMode`. A policy decides which
  requests a log wire logs, before the send and after the result. The
  `logMode` extra changes the log of one request.
- Add: `LogWire` and `LogEntry`. The wire gives one entry for each request
  to a sink.
- Add: the `policy`, `announce`, and `trace` options of `VerboseWire`.
  Without these options, the output does not change.
- Fix: in a zone that runs its own microtasks, for example `fakeAsync` or
  `testWidgets`, a request through `BodyLimitWire` did not complete. A
  streamed request through `OneMinuteWire` also did not complete. These
  wires put the body in a new stream. At the end of the body, the cancel of
  the new stream gave a completed future of the root zone. Such a zone does
  not run the callbacks of that future. Now the wires do not cancel a body
  that is at its end.
- Change: `StreamedResponse.discard` starts the cancel of the body. It does
  not wait until the cancel is complete, for the same reason. The
  transports release the connection when the cancel starts.

## 1.0.0

- Fix: `Response.text` took the charset from a quoted parameter value, for
  example from `type="text/xml; charset=iso-8859-1"`. Then a body that is
  not valid UTF-8 gave text, and not a `DecodeFailure`. Now the parser of
  the `Content-Type` header reads a quoted value as one value. `XmlResponse`,
  `MkAnswer.text`, and `MkQuery.text` also use this parser.
- Fix: `WebLink` kept the `params` map of the caller. A later change to
  that map changed the link. Now the link keeps a copy that cannot change.
- Change: the `WebLink` constructor is not `const`, because it copies
  `params`. Remove `const` from a call such as `const WebLink(...)`.
- Fix: `RestResponse.dispatch` threw the error of a handler that throws.
  Now it returns an `UnexpectedFailure` with the error as its cause, as
  `JsonResponse.decode` returns a `DecodeFailure`.
- Fix: `BasicAuthWire` sent a user name with an encoded colon, for example
  `corp%3Ajeff`, with a `:` in it. The server read `corp` as the user name,
  and the rest as the password. Now the wire gives an
  `InvalidRequestFailure` for such a user name, and sends nothing.
- Fix: `AutoRedirectingWire` followed a `Location` that a transport cannot
  send, for example `//` or a port that is not from 1 to 65535. Then the
  caller got an `InvalidRequestFailure`, and not the redirect reply. Now
  the wire returns the redirect reply.
- Fix: `saveTo` gave a file that exists the default mode of the system,
  for example `rw-r--r--`. Thus the other users could read a private file
  with the mode `rw-------`. Now `saveTo` keeps the mode of a file that
  exists, on Linux and macOS.
- Internal: Add examples of a JSON user, a base64 body, a wire with
  exponential backoff, and the paths of a status.
- Internal: Complete the README for `1.0.0`, and add the request and mock
  examples.
- Internal: Write the documentation comments in ASD-STE100 Simplified
  Technical English.
- `HttpFailure` implements `Exception`.
- Internal: Code formatted.
- Fix: `AutoRedirectingWire` sent an API key header, for example
  `X-Api-Key` of an `Api`, to a different origin. Now a redirect to a
  different origin also removes the headers that many APIs use for keys
  and session tokens. See `AutoRedirectingWire.credentialHeaders`.
- Add `AutoRedirectingWire.extraCredentialHeaders`. It gives the names of
  the other headers that a redirect to a different origin removes.

## 0.7.0

- Fix: a request with a `MultipartBody` or a `FormBody` and a
  `Content-Type` header, for example `application/json` of an `Api`, sent
  that header. The server could not read the body. Now `MkWire` sends the
  type of a multipart body, with its boundary. It sends the type of a form
  body if the header has a different media type.
- Add `EncodedBody.contentTypeFor`, which gives the `Content-Type` that a
  transport sends, and `EncodedBody.fixesMediaType` for a body type that
  you define.
- Add `WebLinkingResponse.all` and `WebLinkingResponse.rel`, which give
  each link, also more than one link with one relation type. Before, a
  later link replaced an earlier link with the same type, for example one
  `alternate` link for each language.
- Change: `WebLinkingResponse.links` keeps the first link for each
  relation type. Before, it kept the last.
- Fix: `AutoRedirectingWire` reads a `Location` with `http` or `https` and
  no host as a browser does. With the scheme of the request, for example
  `https:login`, it is a relative address. With a different scheme, the
  host follows, for example `http:example.com`. The wire also removes the
  white space around the `Location`. Before, such a redirect gave an
  `InvalidRequestFailure`. A `Location` of `https://` with no host gives
  the redirect reply.

## 0.6.1

- Fix: `Response.text` knows the charset names that a browser knows, in
  each style. The comparison ignores letter case, `-`, `_`, and spaces.
  Thus `latin-1`, `ISO8859-1`, and `iso_8859-1` decode as ISO-8859-1.
  Before, these names gave a `DecodeFailure` for a byte above 127. The
  decoder also knows ISO-8859-15, for example `iso-8859-15` and `latin-9`.
- Change: as in a browser, a body labelled ISO-8859-1 decodes as
  Windows-1252, and UTF-8 is tried first, as for Windows-1252. Thus the
  bytes from `0x80` to `0x9F` give, for example, `€` and `“`, not control
  characters.
- Security fix: a `TrustedWire` inside a `PinnedWire` gives an
  `InvalidRequestFailure` and sends nothing. Before, it accepted each
  certificate, also one that the pins do not trust, and thus removed the
  pins with no failure. A `TrustedWire` that wraps a `PinnedWire` does not
  change.

## 0.6.0

- Add `Timeouts.socket`, the longest time with no data between the client
  and the server, and `Timeouts.request`, the time of one full request.
  `Timeouts.read` is now a deprecated name of `Timeouts.request`.
- `Request.validate` refuses a time limit of zero or less.

## 0.5.1

- `AutoRedirectingWire` does not follow a redirect from `https` to `http`.
  It returns that reply. Set `allowDowngrade` to follow it.
- The default directory of `FcCache` on Linux is now in the cache directory
  of the user (`$XDG_CACHE_HOME` or `$HOME/.cache`), not in the shared
  `/tmp`. There, a different user could make the directory first. An
  existing default directory gets the mode `rwx------`.

## 0.5.0

- Add `InsecureRequestFailure`, the failure of a request that a wire did
  not send because it does not use HTTPS. It is not retryable.
- Add `HttpsOnlyWire`, which refuses each request that does not use `https`
  with an `InsecureRequestFailure` and sends nothing. Set `allowLoopback`
  to also send `http` requests to this computer.
- Add `PinnedWire` in `package:treble/io.dart`. It trusts only the TLS
  certificates that you pin, for each `dart:io` client that is made during
  the request. `PinnedWire.httpClient` gives a pinned client to share.

## 0.4.0

- Add `AutoRedirectingWire`, which follows the redirects of a server. A 303
  reply, or a 301 or 302 reply to a `POST`, changes the method to `GET`. A
  redirect to a different origin removes the credential headers.
- Add `CachingWire`, which keeps the responses of `GET` requests in a
  `ResponseStore` and uses them again. It does not keep a failure, a
  response with `Cache-Control: no-store`, or a `Set-Cookie` header. A
  request that matches the `flush` pattern removes all kept responses.
- Add `HeaderBasedCachingWire`, which keeps a response with a version
  header, and asks the server if it changed. A 304 reply gives the kept
  response with the new headers.
- Add `ETagCachingWire`, which uses `ETag` and `If-None-Match`, and
  `LastModifiedCachingWire`, which uses `Last-Modified` and
  `If-Modified-Since`.
- Add `ETagCheckingWire`, which sends a `HEAD` request to check the `ETag`
  of a response in the store of a `CachingWire` before it uses it.
- Add `TokenCache`, which keeps one access token for many requests. It
  calls its `fetch` function one time for requests at the same time.
- Add `TokenAuthWire`, which adds an access token to each request. With a
  `refresh` function, it gets a new token after a 401 reply and sends the
  request again one time. It does not send the token to a different origin
  after a redirect.

## 0.3.0

- Add `package:treble/wires.dart`, the library of the wires. It exports
  `ResponseStore` and `MemoryResponseStore`.
- Add `UserAgentWire`, which adds a `User-Agent` header to a request that
  has none.
- Add `BasicAuthWire`, which sends the user information of the URI as an
  HTTP basic `Authorization` header.
- Add `CookieOptimizingWire`, which joins all `Cookie` headers of a request
  into one header.
- Add `VerboseWire`, which writes each request and each result to a log
  function. It hides the user information, secret headers, and secret
  fields, and cuts a long body.
- Add `RetryWire`, which sends a request again after a retryable failure or
  a status of 500 or more, with a delay between the attempts. A cancel
  stops the delay. A body that cannot be repeated is not sent again.
- Add `OneMinuteWire`, which stops a request that takes more than one
  minute, or a different `limit`, with a `TimeoutFailure`. The limit
  includes all retries.
- Add `BodyLimitWire`, which stops a response body that has more than
  `maxBytes` bytes with a `BodyTooLargeFailure`.
- Add `GzipRequestWire`, which compresses a request body of `minBytes`
  bytes or more with gzip.

## 0.2.0

- Add `package:treble/io.dart` with `MkServerContainer`, an `MkContainer`
  that answers on a real local `HttpServer`.
- Add `StreamedResponse.saveTo` in `package:treble/io.dart`. It writes the
  body to a temporary file as the bytes arrive, then moves it to the target
  file. A failed transfer keeps the old file.
- Add `FcCache`, a cache that keeps response bodies as files in a
  directory. A write is atomic. On Linux and macOS, only the user can read
  the files, and the cache refuses a directory that other users can write.
- Add `FcWire`, a wire that keeps the bodies of `GET` responses with status
  200 in an `FcCache`. A request that matches the `flush` pattern removes
  all kept bodies. The wire does not keep `Set-Cookie` or a response with
  `Cache-Control: no-store`.
- Add `TrustedWire`, a wire for tests that accepts each TLS certificate. It
  has an effect only on a `dart:io` client that is made during the request.

## 0.1.0

- Treble can send HTTP requests. Add `treble_http`, a separate package
  with `HttpWire`, a transport that uses `package:http`. The core package
  has no HTTP client.

## 0.0.6

- Add `ResponseView`, the base class of a `Response` that reads its data
  from a different response and adds methods that check or decode it.
- Add `RestResponse`, a view that checks the status, the headers, and the
  body. A wrong status gives a `StatusFailure`. `dispatch` selects a
  handler for the status or the status class.
- Add `JsonResponse`, a view that decodes the body as JSON. `decode`
  changes the value with a decoder, and `assertJson` checks that a path
  exists.
- Add `XmlResponse`, a view that decodes the body as XML and runs XPath
  queries. Without a charset in the header, it uses the encoding of the XML
  declaration.
- Add `WebLinkingResponse`, a view that reads the links of the `Link`
  headers into a map by relation type, and `WebLink`.
- Add `ResponseViews`, an extension that gives the views of a response:
  `rest`, `json`, `xml`, and `webLinking`.

## 0.0.5

- Add `MkAnswer` in `mock.dart`, an immutable answer of a mock with a
  status, a reason, headers, and a body. `text` and `json` make an answer
  from text or a JSON value.
- Add `MkQuery` in `mock.dart`, an immutable record of a request that a
  mock received, with its method, URI, headers, and body.
- Add `MkAnswers` and `MkContainer`, the interfaces of a mock that gives
  prepared answers and records the requests, and `UnusedAnswersFailure`.
- Add the mock matchers: `hasMethod`, `hasPath`, `hasRoute`, `hasQuery`,
  `hasHeader`, `hasBody`, `hasBodyBytes`, `hasJson`, `answerHasBody`,
  `answerHasHeader`, and `allAnswersUsed`.
- Add `MkWire`, a transport for unit tests that gives prepared answers and
  records the requests with no network. It decompresses a gzip answer, as a
  client does. `describe`, `debugPrint`, `verboseLog`, and `verifyAllUsed`
  show the state of a scenario.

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
