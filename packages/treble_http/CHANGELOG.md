## Unreleased

- `package:treble_http/io.dart` now also exports `package:treble/io.dart`.
- Internal: Test `saveTo` with a large body over `HttpWire`.
- `package:treble_http/treble_http.dart` now also exports
  `package:treble/wires.dart`.
- Internal: Test a stream through `RetryWire`.
- Internal: Add a long-lived `ApiClient` with wires to the shared pool
  example and the README.
- Inside `HttpsOnlyWire` or `PinnedWire`, `HttpWire(followRedirects: true)`
  gives an `InvalidRequestFailure` and sends nothing. The client can follow
  a redirect from `https` to `http` that these wires cannot see.
- Inside `PinnedWire`, `HttpWire()` with no client always uses a `dart:io`
  client, also if `http.runWithClient` selects a different client. Only a
  `dart:io` client gets the pins.
- Internal: Add examples of `TrustedWire` and of the protection against a
  person in the middle, with a test of the second example.

## 0.2.0

- Add `SharedClient`, which creates one `AbortableClient` on first use for
  many requests, and makes a new one after `close`.
- Add `package:treble_http/io.dart` with `pooledClient`, which keeps a pool
  of connections for each host, and `abortableIoClient`, which makes an
  `AbortableClient` from a `dart:io` `HttpClient`.
- `HttpWire` with no client now uses `Timeouts.connect` on a platform with
  `dart:io`. In a browser, the browser controls the connect time.

## 0.1.0

- Add `AbortableClient`, a `package:http` client that stops its network
  activity when the caller aborts a request. Only known clients can become
  one: `AbortableClient()` and `AbortableClient.retry`.
- Add `HttpWire`, a Treble transport that sends requests with a
  `package:http` client. It implements `StreamWire`, so `Request.stream`
  gives the body as it arrives. The cancel token and the read time limit
  abort the request. Use `HttpWire.unchecked` for a client that is not an
  `AbortableClient`.
