## Unreleased

- Add: the wire implements `NamedWire` for a `Trace`. It needs `treble`
  1.1.0.

## 1.0.0

- Internal: Complete the README, and add the examples of a shared and an
  own Dio client.
- Internal: Write the documentation comments in ASD-STE100 Simplified
  Technical English.

## 0.2.2

- Fix: `DioWire` sends the type of a `MultipartBody`, with its boundary,
  in place of a `Content-Type` header of the request. It also sends the
  type of a `FormBody` if the header has a different media type, for
  example `application/json` of an `Api`. Before, the server could not
  read the body.

## 0.2.1

- `DioWire` joins the values of a response header that the server sends on
  more than one line with `, `. Thus `Headers.first` gives all values.
  Each `Set-Cookie` and `Location` value stays apart.
- On a redirect to a different origin, `DioWire` does not use the base
  headers, the base query parameters, or the interceptors of a shared
  client. It keeps the adapter and the time limits of the client.
- Document how `TrustedWire` and `PinnedWire` work with a shared Dio client.

## 0.2.0

- `DioWire` implements `StreamWire`. `Request.stream` gives the body as
  the server sends it. The cancel token and `Timeouts.request` also stop
  the body.
- Apply `Timeouts.socket` in `DioWire`. The limit watches the request
  body, the response headers, and each part of the response body. It stops
  while your code pauses the body.

## 0.1.0

- Add `DioWire`. It sends a request with a Dio client. It applies the
  cancel token, `Timeouts.connect`, and `Timeouts.request`.
