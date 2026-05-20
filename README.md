# Treble

Treble is an HTTP client for Dart. [jcabi-http](https://github.com/jcabi/jcabi-http)
influenced its request API, its wires, and its mock server.

- Treble does not throw. Each operation returns a `Result`.
- Requests and responses are immutable. Use `copyWith` to change a part.
- Wires change how a request is sent, for example with retries or a cache.
- A mock server lets you test your code with real HTTP.
- You choose the transport. The core package has no HTTP client.

## Send a request

A `Request` is immutable. It has a URI, a method, headers, a body, time
limits, a cancel token, and a wire. The wire sends the request. Use
`copyWith` to change a part, and `fetch` to send it.

```dart
final result = await Request(
  uri: Uri.parse('https://example.com').appendPath('users').queryParam('page', 2),
  method: HttpMethod.post,
  headers: Headers.of({'Accept': 'application/json'}),
  body: JsonBody({'name': 'Jeff'}),
  wire: wire,
).fetch();
switch (result) {
  case Ok(:final value):
    print(value.status);
  case Err(:final failure):
    print(failure.message);
}
```

An `Api` makes a `Request` for each call from a base address, common
headers, and time limits.

```dart
final api = Api(base: Uri.parse('https://example.com/v1'), wire: wire);
final user = await api.get('users/7', query: {'expand': 'roles'});
```

A body can be `TextBody`, `BytesBody`, `JsonBody`, `FormBody`,
`MultipartBody`, `StreamBody`, or `GzipBody`. A body keeps a copy of its
data that cannot change. Extend `RequestBody` to send a different format.

## Read the result

`fetch` does not throw. It returns an `Ok` with the `Response`, or an `Err`
with an `HttpFailure`. `map`, `andThen`, `flatMap`, and `recover` chain
the next operation. A future result has the same methods.

```dart
final status = await request.fetch().map((r) => r.status).valueOr(0);
```

`text` uses the charset of the `Content-Type` header. The default is UTF-8.
Use `Request.stream` to read a large body as it arrives.

## Cancel a request

```dart
final token = CancelToken();
final pending = Request(uri: uri, cancelToken: token, wire: wire).fetch();
token.cancel();
final result = await pending; // Err(CancelledFailure)
```

## Test without a network

`FakeWire` in `package:treble/mock.dart` gives a fixed response, or the
result of a handler.

```dart
final wire = FakeWire(response: DefaultResponse.text(status: 200, body: 'hi'));
```

## Status

Treble is in development. The API can change before `1.0.0`.

## Licence

Treble is licensed under the MIT licence. See [LICENSE](LICENSE).
