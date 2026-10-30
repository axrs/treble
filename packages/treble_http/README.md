# treble_http

A [Treble](../../README.md) transport that sends requests with the
[`package:http`](https://pub.dev/packages/http) client.

## Use `package:http` as the transport

Set `HttpWire` as the `wire` of an `Api` or a `Request`. All Treble wires, views, and
results work the same. This library also exports `package:treble/treble.dart`
and `package:treble/wires.dart`, so you need one import.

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
| `pooledClient()` (`io.dart`) | An `IOClient` with a pool of connections for each host. |
| `abortableIoClient(httpClient)` (`io.dart`) | An `IOClient` from a `dart:io` `HttpClient` that you configure. |

To use a different client, for example `cupertino_http` or a `MockClient`,
use `HttpWire.unchecked(client: ...)`. If that client ignores an abort, a
cancel does not stop the request. The wire returns the failure immediately,
but the server can complete the request.

- If `client` is `null`, the wire creates an `AbortableClient` for each
  request and closes it after the response.
- If you supply a `client`, you own it. Close it when your app stops.
- `SharedClient` creates one client on first use, and many requests share it.
- `pooledClient` (in `package:treble_http/io.dart`) creates a client that
  keeps a pool of connections for each host.

```dart
import 'package:treble_http/io.dart';

final pool = SharedClient(create: () => pooledClient(maxConnectionsPerHost: 6));
final wire = HttpWire(client: pool.client);
// Send requests with this wire.
await pool.close();
```

## Behaviour

- `stream` gives the body as the server sends it. Use it for a large body,
  for example a file download. The cancel token and the limits of
  `Timeouts` also stop the body transfer.

- Each response is an `Ok`, also for a status of 400 or more.
- The Treble `CancelToken`, `Timeouts.socket`, and `Timeouts.request` abort
  the request through `http.Abortable`. An `AbortableClient` stops the
  network activity.
- `Timeouts.socket` starts when the client starts to send the request body.
  An `IOClient` does that after it connects. A `RetryClient` or a browser
  client reads the body first, so the time also includes the connect time.
- The wire does not see the attempts of `AbortableClient.retry` or the
  redirects of `followRedirects: true`. Then `Timeouts.socket` and
  `Timeouts.request` include all of them, also if the server replies at once
  each time. `RetryWire` and `AutoRedirectingWire` start new limits for
  each call.
- Inside `HttpsOnlyWire` or `PinnedWire`, `followRedirects: true` gives an
  `InvalidRequestFailure` and sends nothing, because the client can follow
  a redirect from `https` to `http` that these wires cannot see. Use
  `AutoRedirectingWire`.
- Inside `PinnedWire`, `HttpWire()` with no client always uses a `dart:io`
  client, also if `http.runWithClient` selects a different client. Only a
  `dart:io` client gets the pins.
- `HttpWire` applies `Timeouts.connect` only to the client that it creates
  when `client` is `null`, on a platform with `dart:io`. `package:http` has
  no connect limit for each request. For your own client, set the limit on
  the client, for example with `pooledClient(connectTimeout: ...)`.

## Share connections in a long-lived app

A new client opens a new TCP connection, and HTTPS adds a TLS handshake.
Share one client to use open connections again. Make one API object when
the app starts, and close it when the app stops.

```dart
final class ApiClient {
  ApiClient(Uri home)
    : _pool = SharedClient(
        create: () => pooledClient(
          maxConnectionsPerHost: 4,
          idleTimeout: const Duration(seconds: 30),
          connectTimeout: const Duration(seconds: 5),
        ),
      ) {
    _api = Api(base: home, wire: HttpWire(client: _pool.client))
        .through(UserAgentWire.decorator(agent: 'Example/1.0'))
        .through(ETagCachingWire.decorator())
        .through(RetryWire.decorator(attempts: 2));
  }

  final SharedClient _pool;
  late final Api _api;

  Future<Result<String>> get(String path) =>
      _api.get(path).andThen((r) => r.rest.assertSuccess()).andThen((r) => r.text);

  Future<void> close() => _pool.close();
}
```

Each call uses the same `Api`. Thus all calls share these items:

- The pooled client and its open connections.
- The store of the caching decorator.
- The options of each wire.

On a local server, the example gives these results:

| Setup | Requests | Connections |
| --- | --- | --- |
| `HttpWire()` with no client | 5 in sequence | 5 |
| Shared `pooledClient` | 5 in sequence | 1 |
| Shared `pooledClient(maxConnectionsPerHost: 2)` | 6 in parallel | 2 |

## Examples

| File | Contents |
| --- | --- |
| `example/shared_pool_example.dart` | A shared pool, a long-lived `ApiClient`, and a count of connections. |
| `example/trusted_wire_example.dart` | `TrustedWire` and a local HTTPS server with a self-signed certificate. |
| `example/mitm_protection_example.dart` | `HttpsOnlyWire`, `PinnedWire`, and `AutoRedirectingWire` against a local person in the middle, and a shared client with pins. |

Run an example from this directory, for example
`dart run example/shared_pool_example.dart`.
