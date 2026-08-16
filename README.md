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

The cancel token and the time limit also stop the body transfer.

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
