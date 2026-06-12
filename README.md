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


## Status

Treble is in development. The API can change before `1.0.0`.

## Licence

Treble is licensed under the MIT licence. See [LICENSE](LICENSE).
