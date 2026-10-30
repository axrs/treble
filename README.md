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

## Add wires

Each wire wraps the wires before it. The last wire that you add gets the
request first.

```dart
import 'package:treble_http/treble_http.dart';

final request = Request(uri: Uri.parse('https://example.com'), wire: const HttpWire())
    .through(UserAgentWire.decorator(agent: 'MyApp/1.0'))
    .through(ETagCachingWire.decorator())
    .through(RetryWire.decorator(attempts: 5));
```

A wire that has no options is a tear-off, for example `BasicAuthWire.new`.
A wire that has options has a static `decorator` method. It returns a
`WireDecorator` with these options. You can also write the function
yourself, for example `(origin) => RetryWire(origin, attempts: 5)`.

| Wire | Function |
| --- | --- |
| `UserAgentWire` | Adds a `User-Agent` header. |
| `BasicAuthWire` | Adds basic authentication from the URI. |
| `TokenAuthWire` | Adds a token, and gets a new token after a 401 reply. |
| `VerboseWire` | Writes requests and results to a log function. It hides credentials and cuts long bodies. |
| `RetryWire` | Sends again after a failure or a 5xx status. Set `retryWhen` to change the rule. |
| `OneMinuteWire` | Stops a request after a time limit. |
| `GzipRequestWire` | Compresses each large request body with gzip. |
| `AutoRedirectingWire` | Follows redirects. A 303 changes to `GET`. A redirect to a different origin removes credentials. It does not follow a redirect from `https` to `http`. |
| `CookieOptimizingWire` | Puts all cookies into one header. |
| `CachingWire` | Keeps successful `GET` responses in a store. |
| `ETagCachingWire` | Uses `ETag` and `If-None-Match`. |
| `ETagCheckingWire` | Sends a `HEAD` request to check the `ETag` of a cached response. |
| `LastModifiedCachingWire` | Uses `Last-Modified` and `If-Modified-Since`. |
| `FcWire` (`io.dart`) | Keeps `GET` bodies in files, by URI and headers. |
| `TrustedWire` (`io.dart`) | Accepts each TLS certificate. Use it only for tests. |

`fetch` makes new wires for each call. The `decorator` method of a caching
wire creates one store, and each wire from that decorator uses it. Thus
requests that use one decorator share the kept responses. If you write the
function yourself, supply a store to keep the data between calls.

### The order of the wires

The transport, for example `HttpWire`, is the inner wire. Each call to
`through` wraps the wires before it in a new wire. Thus the request goes
in from the last wire that you add to the transport. The result comes out
in the opposite order, from the transport to the last wire.

```dart
final api = Api(base: home, wire: const HttpWire())
    .through(BodyLimitWire.decorator(maxBytes: 10 * 1024 * 1024)) // added first: inside
    .through(CachingWire.decorator())
    .through(TokenAuthWire.decorator(token: tokens.token)); // added last: outside
```

```mermaid
sequenceDiagram
    participant Caller as Caller (fetch)
    participant Token as TokenAuthWire (added last)
    participant Cache as CachingWire
    participant Limit as BodyLimitWire (added first)
    participant Http as HttpWire (transport)
    participant Server

    Caller->>Token: Request
    Token->>Cache: Request + Authorization header
    alt the store has the response
        Cache-->>Token: kept Response
    else the store does not have it
        Cache->>Limit: Request + Authorization header
        Limit->>Http: Request + Authorization header
        Http->>Server: HTTP request
        Server-->>Http: HTTP response
        Http-->>Limit: Response
        Limit-->>Cache: Response, or BodyTooLargeFailure
        Cache-->>Token: result (the store keeps a 2xx Response)
    end
    Token-->>Caller: Ok(Response) or Err(failure)
```

Each wire can change the request on the way in, and the result on the way
out. A wire can also give a result without a call to the wire inside it,
for example `CachingWire` with a kept response. Some wires call the wire
inside them more than one time: `RetryWire` for each attempt,
`AutoRedirectingWire` for each redirect, and `TokenAuthWire` after a 401
reply.

The wires of an `Api` go to each of its requests. A wire that you add to
that request with `Request.through` wraps the wires of the `Api`. Thus it
gets the request first. `Request.stream` uses the same order.

The order of the wires is important in two cases:

- Add each wire that adds credentials, for example `TokenAuthWire` or
  `BasicAuthWire`, after each caching wire (`CachingWire`,
  `ETagCachingWire`, `LastModifiedCachingWire`, `ETagCheckingWire`, and
  `FcWire`). A caching wire makes its key from the headers that the request
  has when it gets to the wire. If the token wire is inside the caching
  wire, the key has no token, and different users get the same response.
- Add `BodyLimitWire` before each caching wire. A caching wire reads the
  full body into memory. If `BodyLimitWire` wraps a caching wire, the limit
  applies only after the body is in memory.

```dart
final api = Api(base: home, wire: const HttpWire())
    .through(BodyLimitWire.decorator(maxBytes: 10 * 1024 * 1024))
    .through(CachingWire.decorator())
    .through(TokenAuthWire.decorator(token: tokens.token, refresh: tokens.refresh));
```

A wire of your own can return a failure of your own. Extend `HttpFailure`.
Set `retryable` to `true` if `RetryWire` must send the request again.

`RetryWire` sends again each method, also `POST` and `PATCH`. A failure or
a 5xx reply does not show if the server did the work. For example, the
server can save a payment and then fail to reply. Then a new attempt can do
the work two times. Decide for each request. Add the wire only to requests
that are safe to send again. Or give the request an `Idempotency-Key`
header that lets the server find a repeated request.

```dart
final reads = api.through(RetryWire.decorator());
final orders = await reads.get('orders');

// A payment is not safe to send again. Send it without RetryWire.
final payment = await api.post(
  'payments',
  body: JsonBody({'amount': 5}),
  headers: Headers.of({'Idempotency-Key': key}),
);
```

By default, `RetryWire` sends again after a status of 500 or more. Each
attempt makes the caller wait. Set `retryWhen` to select the results that
the wire retries. This example retries a 503 and a 429 only:

```dart
final request = Request(uri: Uri.parse('https://example.com'), wire: const HttpWire()).through(
  RetryWire.decorator(
    retryWhen: (result) => switch (result) {
      Ok(value: Response(status: 503 || 429)) => true,
      Ok() => false,
      Err(:final failure) => failure.retryable,
    },
  ),
);
```

```dart
final class RateLimitFailure extends HttpFailure {
  const RateLimitFailure(this.retryAfter)
    : super('The server refused the request rate.');

  final Duration retryAfter;

  @override
  bool get retryable => true;
}
```

The set of failures is open. Thus a `switch` on a failure must have a
default case.

### Check a cached response

A `CachingWire` keeps a response with no time limit. To check that the
server did not change the resource, add `ETagCheckingWire.cached`. It adds
a `CachingWire` and an `ETagCheckingWire` that share one store.

```dart
final api = Api(base: home, wire: const HttpWire())
    .through(ETagCheckingWire.cached());
```

For a cached `GET` response, the wire sends a `HEAD` request first. If the
reply has the same `ETag`, the wire returns the cached response. Otherwise,
it sends the `GET` request, and the cache keeps the new response. Set
`checkMethod` to use a different method for the check.

If the check or the request fails, or the server replies with a status of
500 or more, the wire returns that result and keeps the cached response.
The next request checks it again.

The wire cannot check a cached response with no `ETag`. Thus it sends the
`GET` request again. Use `ETagCachingWire` for a server that replies to
`If-None-Match` with status 304. That needs one request in place of two.

### Send an access token

`TokenAuthWire` adds `Authorization: Bearer <token>` to each request. If the
server replies with status 401, the wire gets a new token and sends the
request again, one time.

A `TokenCache` keeps one token for all requests. If many requests need a
token at the same time, the cache gets it one time only. After parallel 401
replies, the cache gets one new token for all requests.

```dart
final tokens = TokenCache(fetch: () => login());
final api = Api(base: Uri.parse('https://example.com/v1'), wire: const HttpWire())
    .through(TokenAuthWire.decorator(token: tokens.token, refresh: tokens.refresh));

Future<Result<String>> login() => Api(base: Uri.parse('https://auth.example.com'), wire: const HttpWire())
    .post('token', body: FormBody().param('grant_type', 'client_credentials'))
    .andThen((r) => r.rest.assertStatus(200))
    .andThen(
      (r) => r.json.decode(
        (json) => switch (json) {
          {'access_token': final String token} => Ok(token),
          _ => const Err<String>(AuthFailure('The reply has no token.')),
        },
      ),
    );
```

For an API key in a different header, set `header` and an empty `scheme`:

```dart
api.through(TokenAuthWire.decorator(token: () => Ok(apiKey), header: 'X-Api-Key', scheme: ''));
```

If the token function gives a failure, for example an `AuthFailure`, the
request returns that failure and the wire sends nothing.

`TokenCache` is safe for all interleavings of `token`, `refresh`, and
`clear` in one isolate:

- Call `clear` when the user logs out. A fetch that started before `clear`
  does not keep its token, and later calls do not wait for it.
- A `fetch` function that sends its request through the same cache gets an
  `AuthFailure`. It does not wait for itself.
- A fetch that takes longer than `timeout` (default 30 seconds) gives an
  `AuthFailure`. The next call fetches again.
- Isolates do not share memory. Each isolate has its own cache and token.

### Stop a person in the middle

A person in the middle of the connection can read and change a request
without TLS. With TLS, the transport checks the certificate of the server
against the root certificates of the device. Two wires add more
protection.

`HttpsOnlyWire` refuses each request that does not use `https`. It gives an
`InsecureRequestFailure` and sends nothing. Add it first, so that it wraps
the transport. Then it also checks each redirect and each new attempt.
Set `allowLoopback` to send `http` to `localhost`, `127.x.x.x`, or `::1`,
for example to a development server.

```dart
final api = Api(base: Uri.parse('https://example.com/v1'), wire: const HttpWire())
    .through(HttpsOnlyWire.decorator())
    .through(AutoRedirectingWire.decorator())
    .through(TokenAuthWire.decorator(token: tokens.token));
```

`AutoRedirectingWire` does not follow a redirect from `https` to `http`. It
returns that reply. Set `allowDowngrade` to follow it.

`PinnedWire` (`io.dart`) trusts only the certificates that you pin. Thus it
also stops a person in the middle that has a certificate that the device
trusts, for example from a root certificate that a user or a company
added. Pin the certificate of the server, or of the authority that signed
it. Pin more than one, for example also the next certificate, so that a
new server certificate does not stop your app.

```dart
import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

final pins = PinnedWire.decorator(certificates: [File('ca.pem').readAsBytesSync()]);
final api = Api(base: Uri.parse('https://example.com/v1'), wire: const HttpWire()).through(pins);
```

The TLS handshake checks the pins before the client sends the request. A
server that the pins do not trust gives a `ConnectionFailure`, and gets no
part of the request. `PinnedWire` refuses a request without `https` with an
`InsecureRequestFailure`.

`HttpsOnlyWire` and `PinnedWire` cannot see a redirect that the client of
the transport follows by itself. Such a redirect can go from `https` to
`http`. Thus inside these wires, `HttpWire` with `followRedirects: true`
gives an `InvalidRequestFailure` and sends nothing.
Use `AutoRedirectingWire` to follow redirects.

`PinnedWire` has an effect only on a client that the transport creates
while it sends the request, for example `HttpWire()` with no client. Inside `PinnedWire`, `HttpWire()` always uses a `dart:io` client,
also if `http.runWithClient` selects a different client, for example a
`CupertinoClient`. `PinnedWire` does not protect a client that you supply.
Give such a client the `HttpClient` of `PinnedWire.httpClient`:

```dart
// httpClient gives a failure only for certificates that are not valid.
final pinned = PinnedWire.httpClient(certificates: [File('ca.pem').readAsBytesSync()]).valueOrNull!;
final shared = SharedClient(create: () => abortableIoClient(pinned));
final api = Api(base: Uri.parse('https://example.com/v1'), wire: HttpWire(client: shared.client));
```

`PinnedWire` and `PinnedWire.httpClient` create each `HttpClient` themselves.
Thus an `HttpOverrides.global` of the app, or a `TrustedWire` that wraps
`PinnedWire`, does not remove the pins. Do not add a `TrustedWire` inside
it. To add a client certificate for mutual TLS, give a `configure`
function. It receives the `SecurityContext` of the pins:

```dart
final pins = PinnedWire.decorator(
  certificates: [File('ca.pem').readAsBytesSync()],
  configure: (context) => context
    ..useCertificateChain('client.pem')
    ..usePrivateKey('client_key.pem'),
);
```

If code inside `PinnedWire` creates an `HttpClient` with a
`SecurityContext` of its own, `PinnedWire` cannot keep that context and the
pins. Then the request gives an `InvalidRequestFailure` and sends nothing.

The pins apply only to the requests that go through `PinnedWire`. A
`TokenCache` runs its fetch in the zone where you created it. Thus the
login request of a token function does not get the pins of the API. Give
the login request its own `PinnedWire`. A browser does not let an app pin a
certificate.

The full example is in
`packages/treble_http/example/mitm_protection_example.dart`. It starts
your server, a person in the middle with a certificate that the device
trusts, and a server without TLS. Then it shows where the token goes with
each setup. Run `dart run example/mitm_protection_example.dart` from
`packages/treble_http`. It prints these lines:

```text
1. Your server: Ok 200: hello from api
2. An http address: refused: InsecureRequestFailure
3. A redirect to http: not followed: 302 to http://127.0.0.1:50520/new
4a. A person in the middle, without pins: Ok 200: hello from interceptor
4b. A person in the middle, with pins: refused: ConnectionFailure
5a. A shared client with pins, your server: Ok 200: hello from api
5b. A shared client with pins, a person in the middle: refused: ConnectionFailure

The interceptor read these tokens: [Bearer SECRET]
The plain server read these tokens: []
```

## Set time limits

`Timeouts` has three limits. Each is `null` by default, which means no
limit. A limit must be more than zero: `Request.validate` refuses a limit of
zero or less with an `InvalidRequestFailure`. A limit that ends gives a
`TimeoutFailure`, which `RetryWire` can send again.

| Limit | Other names | What it limits |
| --- | --- | --- |
| `connect` | connection timeout | The time to open a connection, with the TLS handshake. |
| `socket` | read timeout, idle timeout, `SO_TIMEOUT` | The time with no data between the client and the server. |
| `request` | total timeout of one attempt | The time of one full request and response. |

```dart
final api = Api(
  base: Uri.parse('https://example.com'),
  timeouts: const Timeouts(
    connect: Duration(seconds: 5),
    socket: Duration(seconds: 15),
    request: Duration(minutes: 1),
  ),
  wire: const HttpWire(),
);
final upload = await api.post(
  'files',
  body: BytesBody(bytes),
  timeouts: api.timeouts.copyWith(request: () => null),
);
```

The `socket` time starts again each time that a part of the data moves: a
part of the request body, the response headers, or a part of the response
body. It does not run while your code does not read the body, for example
while it pauses the stream of `Request.stream`.

The limits apply to each call of the transport. A wire that calls the
transport again starts new limits: each attempt of `RetryWire`, each
redirect of `AutoRedirectingWire`, and the check of `ETagCheckingWire`. The
token fetch of `TokenAuthWire` happens before the call, so it has no limit
of `Timeouts`. For one limit on all of this work, add a `OneMinuteWire` as
the last wire:

```dart
final result = await api
    .request('report')
    .through(RetryWire.decorator(attempts: 3))
    .through(OneMinuteWire.decorator(limit: const Duration(seconds: 20)))
    .fetch();
```

A transport does not see the attempts and redirects that its client makes
by itself, for example with `AbortableClient.retry` or
`followRedirects: true`. Then the `socket` and `request` times include all
of them, also if the server replies at once each time. Use `RetryWire` and
`AutoRedirectingWire` in their place.

`HttpWire` applies the limits in these ways:

| Limit | `HttpWire` |
| --- | --- |
| `connect` | Only for the client that the wire creates (`client` is `null`), on a platform with `dart:io`. For your own client, set the limit on the client. |
| `socket` | Starts when the client starts to send the request. |
| `request` | Aborts the request. |

A client can also have limits of its own, and these also apply. The time
that a pool keeps an idle connection open is a limit of the client:

```dart
final client = pooledClient(
  connectTimeout: const Duration(seconds: 5),
  idleTimeout: const Duration(seconds: 15),
);
```

In a browser, the browser controls the connect time and the connections.

## Cancel a request

```dart
final token = CancelToken();
final pending = Request(uri: uri, cancelToken: token, wire: wire).fetch();
token.cancel();
final result = await pending; // Err(CancelledFailure)
```

## Save a large response to a file

`fetch`, `get`, and the other methods read the full body into memory. For a
large body, for example a file download, use `stream`. It returns a
`StreamedResponse` when the headers arrive. Its `body` gives the bytes as
the server sends them.

```dart
import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

final saved = await api
    .stream('files/report.pdf')
    .flatMap((reply) => reply.assertSuccess())
    .flatMap((reply) => reply.saveTo(File('report.pdf')));
// Ok(number of bytes), or the failure. A failed download deletes the file.
```

A `StreamedResponse` has these operations:

| Operation | Function |
| --- | --- |
| `head` | The status and the headers as a `Response` with no body. |
| `assertStatus`, `assertSuccess` | Check the status. A wrong status discards the body. |
| `read()` | Reads the full body and gives a `Response`. |
| `pipe(sink)` | Writes the body to a `StreamConsumer`, and counts the bytes. |
| `saveTo(file)` (`io.dart`) | Writes the body to a file. |
| `discard()` | Stops the transfer and releases the connection. |
| `body` | The raw stream. A failed transfer gives an `HttpFailure` error event. |

Read the body fully, or call `discard`, to release the connection. A body
that you do not read keeps its connection open. With a pool of connections,
other requests can then wait for a free connection.

The cancel token and the limits of `Timeouts` also stop the body transfer.
`Timeouts.request` applies to the full transfer. For a long download, use
`Timeouts.socket` in its place. It stops a transfer that stalls, but not a
transfer that is slow and continues:

```dart
final reply = await api.stream(
  'files/backup.zip',
  timeouts: const Timeouts(connect: Duration(seconds: 5), socket: Duration(seconds: 30)),
);
```

## Keep responses in files

`FcWire` (`io.dart`) keeps the bodies of `GET` responses with status 200 in
an `FcCache`. The key is the URI and the request headers. A request that
matches the `flush` pattern removes all kept bodies.

```dart
import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

final cache = FcCache(path: '/path/to/app/cache');
final api = Api(
  base: Uri.parse('https://example.com/v1'),
  wire: FcWire(const HttpWire(), flush: RegExp('^/v1/users/save'), cache: cache),
);
```

On Linux and macOS, only the user can read the files. Give a `path` in a
directory of your app for private data.

## Accept a self-signed certificate

`TrustedWire` accepts each TLS certificate. Use it only for tests, because
it removes the protection of HTTPS.

```dart
import 'package:treble/io.dart';
import 'package:treble_http/treble_http.dart';

final home = Uri.parse('https://127.0.0.1:8443/');

// Err(ConnectionFailure), because the certificate is not valid.
final refused = await Request(uri: home, wire: const HttpWire()).fetch();

// Ok, because TrustedWire accepts the certificate.
final trusted = await Request(uri: home, wire: const HttpWire()).through(TrustedWire.new).fetch();
```

`TrustedWire` has an effect only on a client that the origin creates while
it sends the request, for example `HttpWire()` with no client. It has no effect
on a client that you supply. Give such a client its own certificate
callback.

```dart
import 'dart:io';

import 'package:treble_http/io.dart';
import 'package:treble_http/treble_http.dart';

final inner = HttpClient()..badCertificateCallback = (_, _, _) => true;
final shared = SharedClient(create: () => abortableIoClient(inner));
final result = await Request(
  uri: home,
  wire: HttpWire(client: shared.client),
).fetch();
await shared.close();
```

The full example, with a local HTTPS server, is in
`packages/treble_http/example/trusted_wire_example.dart`.

## Test without a network

`MkWire` is a mock transport. It gives prepared answers and records each
request. It does not start a server, and it works on each platform. Use it
as the `wire` of an `Api` in a unit test.

```dart
import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

void main() {
  test('creates a user', () async {
    final mock = MkWire()
      ..next(MkAnswer.json(201, {'id': 7}), condition: hasRoute(HttpMethod.post, '/v1/users'))
      ..next(MkAnswer.json(404, {'error': 'none'}));
    final api = Api(base: Uri.parse('https://api.test/v1'), wire: mock);

    final result = await api.post('users', body: JsonBody({'name': 'Jeff'}));

    expect(result.valueOrNull?.status, 201);
    expect(mock.take().valueOrNull, hasJson({'name': 'Jeff'}));
    expect(mock.unused, 1);
  });
}
```

- `next` adds an answer. The `condition` selects the requests that get it,
  and `count` sets how many times the mock gives it.
- `MkAnswer.json` encodes a JSON body and sets the content type.
- `take` returns the oldest request. `takeAll` returns all requests that got
  one answer.
- `unused` is the number of answers that the mock did not give. Check that
  it is `0` to make sure that the code sent all expected requests.
- If no answer agrees with a request, the mock replies with status 500.

### Debug a mock scenario

`describe` returns a report of the mock. The report shows each answer with
its condition and its state, and each request with the answer that it got.
`debugPrint` writes the report. Call it when a test fails and you do not
know which answer a request got.

```dart
mock.debugPrint(); // In a Flutter test: mock.debugPrint(log: debugPrint);
```

```text
MkWire scenario: 3 answers (1 not used), 3 queries (1 with no match)
Answers:
  #1 [USED 1/1] MkAnswer(201 Created)
     when: (`method`: 'POST' and `path`: '/v1/users')
  #2 [PARTLY USED 1/2] MkAnswer(200 OK)
     when: `method`: 'GET'
  #3 [NOT USED 0/1] MkAnswer(404 Not Found)
     when: `path`: '/v1/gone'
Queries:
  1. POST https://api.test/v1/users -> #1 (201)
  2. GET https://api.test/v1/users -> #2 (200)
  3. DELETE https://api.test/v1/nothing -> NO MATCH (500)
```

The states are `USED`, `PARTLY USED`, `NOT USED`, and `NEVER` (a count of
`0`). `take` and `takeAll` do not remove a request from the report.

To find answers that the code does not need, check that the mock gave each
answer. The matcher `allAnswersUsed` shows the report if the check fails.
`verifyAllUsed` does the same check, and returns an `UnusedAnswersFailure`
with the report.

```dart
expect(mock, allAnswersUsed);
```

For each step while the test runs, turn on the verbose log. The mock then
writes each answer that you add, each request that it receives, each
answer that it examines, and why a condition does not match. It also
writes `take` and `takeAll`.

```dart
final mock = MkWire(verboseLog: print); // Or: mock.verboseLog = debugPrint;
```

```text
[MkWire] added answer #1: MkAnswer(201 Created), count 1
[MkWire]   when: (`method`: 'POST' and `path`: '/v1/users')
[MkWire] query #1: GET https://api.test/v1/users
[MkWire]   answer #1 does not match: has `method` with value 'GET' which is different.
[MkWire]       Expected: POST
[MkWire]         Actual: GET
[MkWire]                 ^
[MkWire]        Differ at offset 0
[MkWire]   no answer matches. reply: 500
```

The log shows the headers and the first 500 characters of each request
body. Do not turn it on in a test that sends real secrets. Set
`verboseLog` to `null` to turn it off.

The matchers for a request are `hasRoute`, `hasMethod`, `hasPath`,
`hasQuery`, `hasHeader`, `hasBody`, `hasBodyBytes`, and `hasJson`.

`FakeWire` returns one fixed response. `FakeWire.handler` returns the result
of a function. A handler can also return a failure, to test the failure
pathways of your code.

```dart
final wire = FakeWire.handler(
  (request) => switch (request.uri.path) {
    '/v1/users/7' => Ok(DefaultResponse.text(status: 200, body: '{"id": 7}')),
    '/v1/slow' => const Err(TimeoutFailure('The request time was too long.')),
    _ => const Ok(DefaultResponse(status: 404)),
  },
);
```

## Test with the mock server

`MkServerContainer` starts a real HTTP server on a free port. It has the same
answers and records as `MkWire`. Use it to test a transport, or code that
needs a real address.

```dart
import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

void main() {
  test('sends the name', () async {
    final container = MkServerContainer()..next(MkAnswer.text(200, 'done'));
    final home = (await container.start()).valueOrNull!;
    final result = await Request(
      uri: home.appendPath('users'),
      method: HttpMethod.post,
      body: const TextBody('Jeff'),
      wire: const HttpWire(),
    ).fetch();
    expect(result.valueOrNull?.status, 200);
    expect(
      container.take().valueOrNull,
      allOf(hasMethod(HttpMethod.post), hasPath('/users'), hasBody('Jeff')),
    );
    await container.stop();
  });
}
```

## Status

Treble is in development. The API can change before `1.0.0`.

## Licence

Treble is licensed under the MIT licence. See [LICENSE](LICENSE).
