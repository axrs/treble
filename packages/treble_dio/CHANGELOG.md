## Unreleased

- `DioWire` implements `StreamWire`. `Request.stream` gives the body as the server sends it. The cancel token and `Timeouts.request` also stop the body.

## 0.1.0

- Add `DioWire`. It sends a request with a Dio client. It applies the cancel token, `Timeouts.connect`, and `Timeouts.request`.
