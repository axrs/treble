## Unreleased

- Add `SharedClient`, which creates one `AbortableClient` on first use for
  many requests, and makes a new one after `close`.
- Internal: Test `SharedClient`.

## 0.1.0

- Add `AbortableClient`, a `package:http` client that stops its network
  activity when the caller aborts a request. Only known clients can become
  one: `AbortableClient()` and `AbortableClient.retry`.
- Add `HttpWire`, a Treble transport that sends requests with a
  `package:http` client. It implements `StreamWire`, so `Request.stream`
  gives the body as it arrives. The cancel token and the read time limit
  abort the request. Use `HttpWire.unchecked` for a client that is not an
  `AbortableClient`.
