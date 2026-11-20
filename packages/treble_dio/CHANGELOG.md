## Unreleased

- `DioWire` joins the values of a response header that the server sends on more than one line with `, `. Thus `Headers.first` gives all values. Each `Set-Cookie` and `Location` value stays apart.
- On a redirect to a different origin, `DioWire` does not use the base headers, the base query parameters, or the interceptors of a shared client. It keeps the adapter and the time limits of the client.
- Document how `TrustedWire` and `PinnedWire` work with a shared Dio client.
- Internal: Test that `DioWire` and `HttpWire` give the same responses.

## 0.2.0

- `DioWire` implements `StreamWire`. `Request.stream` gives the body as the server sends it. The cancel token and `Timeouts.request` also stop the body.
- Apply `Timeouts.socket` in `DioWire`. The limit watches the request body, the response headers, and each part of the response body. It stops while your code pauses the body.

## 0.1.0

- Add `DioWire`. It sends a request with a Dio client. It applies the cancel token, `Timeouts.connect`, and `Timeouts.request`.
