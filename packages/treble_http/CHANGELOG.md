## Unreleased

- Internal: Add the `treble_http` package.
- Add `AbortableClient`, a `package:http` client that stops its network
  activity when the caller aborts a request. Only known clients can become
  one: `AbortableClient()` and `AbortableClient.retry`.
- Internal: Add the encoder that changes a Treble `Request` into a
  `package:http` request that an abort can stop.
- Add `HttpWire`, a Treble transport that sends requests with a
  `package:http` client. It implements `StreamWire`, so `Request.stream`
  gives the body as it arrives. The cancel token and the read time limit
  abort the request. Use `HttpWire.unchecked` for a client that is not an
  `AbortableClient`.
- Internal: Test `HttpWire`, `AbortableClient`, and a late reply after an
  abort.
- Internal: Describe `HttpWire`, the clients, and the behaviour in the
  README.
