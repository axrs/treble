## Unreleased

- Internal: Add the `treble_http` package.
- Add `AbortableClient`, a `package:http` client that stops its network
  activity when the caller aborts a request. Only known clients can become
  one: `AbortableClient()` and `AbortableClient.retry`.
- Internal: Add the encoder that changes a Treble `Request` into a
  `package:http` request that an abort can stop.
