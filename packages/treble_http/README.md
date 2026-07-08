# treble_http

A [Treble](../../README.md) transport that sends requests with the
[`package:http`](https://pub.dev/packages/http) client.

## Use `package:http` as the transport

Set `HttpWire` as the `wire` of an `Api` or a `Request`. All Treble views
and results work the same. This library also exports
`package:treble/treble.dart`, so you need one import.

```dart
import 'package:treble_http/treble_http.dart';

final api = Api(base: Uri.parse('https://example.com'), wire: const HttpWire());
final result = await api.get('users');
```

## The client

`HttpWire` takes an `AbortableClient`. This client always stops its network
activity when you cancel a request. Only known clients can become an
`AbortableClient`:

| Constructor | Client |
| --- | --- |
| `AbortableClient()` | The platform client: `IOClient` on the VM and Flutter, `BrowserClient` on the web. |
| `AbortableClient.retry(inner)` | A `RetryClient` that wraps a different `AbortableClient`. |

To use a different client, for example `cupertino_http` or a `MockClient`,
use `HttpWire.unchecked(client: ...)`. If that client ignores an abort, a
cancel does not stop the request. The wire returns the failure immediately,
but the server can complete the request.

- If `client` is `null`, the wire creates an `AbortableClient` for each
  request and closes it after the response.
- If you supply a `client`, you own it. Close it when your app stops.

## Behaviour

- `stream` gives the body as the server sends it. Use it for a large body,
  for example a file download. The cancel token and the read time limit
  also stop the body transfer.
- Each response is an `Ok`, also for a status of 400 or more.
- The Treble `CancelToken` and `Timeouts.read` abort the request through
  `http.Abortable`. An `AbortableClient` stops the network activity.
