# treble_dio

A [Treble](../../README.md) transport that sends requests with the
[Dio](https://pub.dev/packages/dio) HTTP client.

Treble uses `package:http` by default. Use this package if your app already
uses Dio, or if you need Dio interceptors, adapters, or options.

## Use Dio as the transport

Set `DioWire` as the `wire` of an `Api` or a `Request`. All Treble wires, views, and
results work the same. This library also exports `package:treble/treble.dart`
and `package:treble/wires.dart`, so you need one import.

```dart
import 'package:dio/dio.dart';
import 'package:treble_dio/treble_dio.dart';

final client = Dio();
final api = Api(
  base: Uri.parse('https://example.com'),
  wire: DioWire(client: client),
).through(RetryWire.decorator(attempts: 5));

final result = await api.get('users').andThen((r) => r.rest.assertStatus(200));
```

Make one `Api` with the wire, and share it for all calls.

## The client

- If you supply a `client`, you own it. Close it when your app stops.
- If `client` is `null`, the wire creates a client for each request and
  closes it after the response.
- The interceptors and the base options of your client apply to each
  request.

## Behaviour

- `stream` gives the body as the server sends it. Use it for a large body,
  for example a file download. The cancel token and the limits of
  `Timeouts` also stop the body transfer.

- Each response is an `Ok`, also for a status of 400 or more. Use a status
  check, for example `assertStatus` or `dispatch`, to select a pathway.
- The Treble `CancelToken` cancels the Dio request.
- `Timeouts.connect` sets the Dio connect timeout for each request. The
  time includes the wait for a free connection.
- `Timeouts.socket` limits the time with no data. It starts when the wire
  calls Dio, thus it also includes the time of the interceptors of the
  client, the wait for a free connection, and the connect time. The wire
  does not use the Dio `receiveTimeout`, because Dio also runs that time
  while your code pauses the body.
- With `followRedirects: true`, the limits include all redirects, because
  the wire does not see them. Each redirect of `AutoRedirectingWire` starts
  new limits.
- `Timeouts.request` cancels the request and gives a `TimeoutFailure`.
- A limit of the `BaseOptions` of your client also applies.
- `followRedirects` and `maxRedirects` set the redirect rules of Dio. The
  default is not to follow. Use `AutoRedirectingWire` to follow redirects,
  because Dio keeps a custom credential header on a redirect to a different
  server. Inside `HttpsOnlyWire` or `PinnedWire`, `followRedirects: true`
  gives an `InvalidRequestFailure` and sends nothing, because Dio can follow
  a redirect from `https` to `http` that these wires cannot see.

## Failures

| Dio error | Treble failure |
| --- | --- |
| Cancel from the `CancelToken` | `CancelledFailure` |
| Cancel from `Timeouts.socket` or `Timeouts.request` | `TimeoutFailure` |
| Connect, send, or receive timeout | `TimeoutFailure` |
| All other errors | `ConnectionFailure` |

## Share connections in a long-lived app

Share one `Dio` client for all requests. Its adapter keeps the connections
open between requests. Set the pool size and the idle time on the
`HttpClient` that the adapter creates.

```dart
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:treble_dio/treble_dio.dart';

final client = Dio(BaseOptions(connectTimeout: const Duration(seconds: 5)))
  ..httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => HttpClient()
      ..maxConnectionsPerHost = 4
      ..idleTimeout = const Duration(seconds: 30),
  );
final base = Request(uri: home, wire: DioWire(client: client))
    .through(RetryWire.decorator(attempts: 2));

// Use base.copyWith for each request. Close the client when the app stops.
client.close();
```

On a local server, the example gives these results:

| Setup | Requests | Connections |
| --- | --- | --- |
| `DioWire()` with no client | 5 in sequence | 5 |
| Shared `Dio` client | 5 in sequence | 1 |
| Shared `Dio` client with `maxConnectionsPerHost = 2` | 6 in parallel | 2 |

## Examples

| File | Contents |
| --- | --- |
| `example/treble_dio_example.dart` | Dio with an interceptor, Treble wires, and a JSON decoder. |
| `example/shared_dio_example.dart` | A shared Dio client, a pool limit, and a count of connections. |

Run an example from this directory, for example
`dart run example/shared_dio_example.dart`.
