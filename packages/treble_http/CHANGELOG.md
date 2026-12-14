## Unreleased

- Add: the wire implements `NamedWire` for a `Trace`. It needs `treble`
  1.1.0.

## 1.0.0

- Internal: Write the documentation comments in ASD-STE100 Simplified
  Technical English.

## 0.3.2

- Fix: `HttpWire` sends the type of a `MultipartBody`, with its boundary,
  in place of a `Content-Type` header of the request. It also sends the
  type of a `FormBody` if the header has a different media type, for
  example `application/json` of an `Api`. Before, the server could not
  read the body.

## 0.3.1

- `HttpWire` checks the time limits of a request before the client opens,
  and gives an `InvalidRequestFailure` for a limit of zero or less.
- A request body that is a list of bytes but not a `Uint8List` goes to the
  client as one copy, as the `bodyBytes` of a `package:http` request does.

## 0.3.0

- `HttpWire` reads `Timeouts.request` in place of the deprecated
  `Timeouts.read`.
- `HttpWire` applies `Timeouts.socket`. The limit starts again each time
  that a part of the request body, the response headers, or a part of the
  response body moves. `Timeouts.request` applies to the full request.

## 0.2.1

- `package:treble_http/io.dart` now also exports `package:treble/io.dart`.
- `package:treble_http/treble_http.dart` now also exports
  `package:treble/wires.dart`.
- Inside `HttpsOnlyWire` or `PinnedWire`, `HttpWire(followRedirects: true)`
  gives an `InvalidRequestFailure` and sends nothing. The client can follow
  a redirect from `https` to `http` that these wires cannot see.
- Inside `PinnedWire`, `HttpWire()` with no client always uses a `dart:io`
  client, also if `http.runWithClient` selects a different client. Only a
  `dart:io` client gets the pins.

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
