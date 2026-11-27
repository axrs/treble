import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

final class _TagWire implements Wire {
  const _TagWire(this.origin, this.tag, this.log);

  final Wire origin;
  final String tag;
  final List<String> log;

  @override
  Future<Result<Response>> send(Request request) {
    log.add(tag);
    return origin.send(request);
  }
}

final class _ThrowingWire implements Wire {
  const _ThrowingWire();

  @override
  Future<Result<Response>> send(Request request) => throw StateError('broken');
}

void main() {
  group('Result', () {
    test('folds an Ok and an Err', () {
      const Result<int> ok = Ok(1);
      const Result<int> err = Err(ConnectionFailure('down'));
      expect(ok.fold(ok: (v) => 'v$v', err: (f) => f.message), 'v1');
      expect(err.fold(ok: (v) => 'v$v', err: (f) => f.message), 'down');
    });

    test('maps the value of an Ok only', () {
      expect(const Ok(2).map((v) => v * 2).valueOrNull, 4);
      const Result<int> err = Err(TimeoutFailure('slow'));
      final mapped = err.map((v) => v * 2);
      expect(mapped.valueOrNull, isNull);
      expect(mapped.failureOrNull, isA<TimeoutFailure>());
    });

    test('flatMap chains an Ok and stops at an Err', () async {
      final chained = await const Ok(2).flatMap((v) async => Ok('$v'));
      expect(chained.valueOrNull, '2');
      var called = false;
      const Result<int> err = Err(CancelledFailure());
      final stopped = await err.flatMap((v) {
        called = true;
        return Ok(v);
      });
      expect(called, isFalse);
      expect(stopped.failureOrNull, isA<CancelledFailure>());
    });

    test('andThen chains an Ok and stops at an Err', () {
      expect(const Ok(2).andThen((v) => Ok('$v')).valueOrNull, '2');
      expect(
        const Ok(2).andThen<int>((v) => const Err(DecodeFailure('bad'))).failureOrNull,
        isA<DecodeFailure>(),
      );
      var called = false;
      const Result<int> err = Err(CancelledFailure());
      final stopped = err.andThen((v) {
        called = true;
        return Ok(v);
      });
      expect(called, isFalse);
      expect(stopped.failureOrNull, isA<CancelledFailure>());
    });

    test('recover changes an Err and keeps an Ok', () async {
      const Result<int> err = Err(TimeoutFailure('slow'));
      final recovered = await err.recover(
        (failure) => switch (failure) {
          TimeoutFailure() => const Ok(0),
          _ => Err(failure),
        },
      );
      expect(recovered.valueOrNull, 0);
      final kept = await err.recover((failure) async => Err(failure));
      expect(kept.failureOrNull, isA<TimeoutFailure>());
      var called = false;
      final ok = await const Ok(1).recover((failure) {
        called = true;
        return const Ok(2);
      });
      expect(called, isFalse);
      expect(ok.valueOrNull, 1);
    });
  });

  group('Result helpers', () {
    test('isOk and isErr tell the kind of result', () {
      const Result<int> ok = Ok(1);
      const Result<int> err = Err(CancelledFailure());
      expect([ok.isOk, ok.isErr], [true, false]);
      expect([err.isOk, err.isErr], [false, true]);
    });

    test('valueOr gives the value or the fallback', () {
      const Result<int> ok = Ok(1);
      const Result<int> err = Err(CancelledFailure());
      expect(ok.valueOr(0), 1);
      expect(err.valueOr(0), 0);
      const Result<int?> nullOk = Ok(null);
      expect(nullOk.valueOr(5), isNull);
    });

    test('valueOr waits for a future result', () async {
      expect(await Future.value(const Ok(3) as Result<int>).valueOr(0), 3);
      expect(await Future.value(const Err<int>(CancelledFailure()) as Result<int>).valueOr(0), 0);
    });
  });

  group('FutureResult', () {
    Future<Result<int>> ok(int v) async => Ok(v);
    Future<Result<int>> err() async => const Err(TimeoutFailure('slow'));

    test('chains a future Ok without an inner await', () async {
      final result = await ok(2).map((v) => v + 1).andThen((v) => Ok(v * 2)).flatMap((v) async => Ok('$v'));
      expect(result.valueOrNull, '6');
    });

    test('stops at a future Err and recovers it', () async {
      var called = false;
      final result = await err()
          .andThen((v) {
            called = true;
            return Ok(v);
          })
          .recover((failure) => const Ok(0));
      expect(called, isFalse);
      expect(result.valueOrNull, 0);
    });

    test('folds a future result', () async {
      expect(await ok(1).fold(ok: (v) => 'v$v', err: (f) => f.message), 'v1');
      expect(await err().fold(ok: (v) => 'v$v', err: (f) => f.message), 'slow');
    });
  });

  group('StatusClass', () {
    test('gives the class of each status', () {
      const cases = {
        99: StatusClass.unknown,
        100: StatusClass.informational,
        199: StatusClass.informational,
        200: StatusClass.success,
        299: StatusClass.success,
        300: StatusClass.redirection,
        399: StatusClass.redirection,
        400: StatusClass.clientError,
        499: StatusClass.clientError,
        500: StatusClass.serverError,
        599: StatusClass.serverError,
        600: StatusClass.unknown,
      };
      for (final MapEntry(key: status, value: expected) in cases.entries) {
        expect(StatusClass.of(status), expected, reason: '$status');
        expect(DefaultResponse(status: status).statusClass, expected, reason: '$status');
      }
    });

    test('gives the status flags of a response', () {
      final ok = DefaultResponse(status: 204);
      final missing = DefaultResponse(status: 404);
      final broken = DefaultResponse(status: 502);
      expect([ok.isSuccess, ok.isClientError, ok.isServerError], [true, false, false]);
      expect([missing.isSuccess, missing.isClientError, missing.isServerError], [false, true, false]);
      expect([broken.isSuccess, broken.isClientError, broken.isServerError], [false, false, true]);
    });

    test('a switch selects an arm from the status class', () {
      String pathway(Response response) => switch (response) {
        Response(status: 409) => 'conflict',
        Response(statusClass: StatusClass.clientError) => 'client',
        Response(statusClass: StatusClass.serverError) => 'server',
        _ => 'other',
      };
      expect(pathway(DefaultResponse(status: 409)), 'conflict');
      expect(pathway(DefaultResponse(status: 422)), 'client');
      expect(pathway(DefaultResponse(status: 503)), 'server');
      expect(pathway(DefaultResponse(status: 200)), 'other');
    });
  });

  group('Headers', () {
    test('ignores the letter case of names', () {
      final headers = Headers.of({'Content-Type': 'text/plain'});
      expect(headers.first('content-type'), 'text/plain');
      expect(headers.values('CONTENT-TYPE'), ['text/plain']);
      expect(headers.contains('x-other'), isFalse);
    });

    test('add returns a new instance and keeps the original', () {
      const empty = Headers.empty();
      final one = empty.add('Accept', 'a');
      final two = one.add('accept', 'b');
      expect(empty.isEmpty, isTrue);
      expect(one.values('Accept'), ['a']);
      expect(two.values('Accept'), ['a', 'b']);
    });

    test('set replaces and reset removes all values', () {
      final headers = Headers.of({
        'Accept': ['a', 'b'],
        'X-Id': 7,
      });
      expect(headers.set('ACCEPT', 'c').values('accept'), ['c']);
      final reset = headers.reset('accept');
      expect(reset.values('Accept'), isEmpty);
      expect(reset.first('x-id'), '7');
      expect(headers.values('Accept'), ['a', 'b']);
    });

    test('toMap groups values by lower-case name', () {
      final headers = const Headers.empty().add('A', '1').add('a', '2');
      expect(headers.toMap(), {
        'a': ['1', '2'],
      });
    });

    test('entries cannot be changed', () {
      final headers = Headers.of({'A': '1'});
      expect(
        () => headers.entries.add(const MapEntry('B', '2')),
        throwsUnsupportedError,
      );
    });

    test('compares by content', () {
      expect(Headers.of({'A': '1'}), Headers.of({'a': '1'}));
      expect(Headers.of({'A': '1'}), isNot(Headers.of({'A': '2'})));
    });
  });

  group('RequestUri', () {
    final home = Uri.parse('http://localhost:80/base/?a=1');

    test('adds query parameters and encodes them', () {
      final uri = home.queryParam('a', 2).queryParam('q', 'x y&z');
      expect(uri.queryParametersAll, {
        'a': ['1', '2'],
        'q': ['x y&z'],
      });
      expect(uri.toString(), contains('q=x+y%26z'));
      expect(home.queryParametersAll, {
        'a': ['1'],
      });
    });

    test('adds a map of query parameters', () {
      final uri = Uri.parse('http://localhost').queryParams({
        'a': ['1', '2'],
        'b': true,
      });
      expect(uri.queryParametersAll, {
        'a': ['1', '2'],
        'b': ['true'],
      });
    });

    test('appends path segments', () {
      expect(home.appendPath('/x/y').path, '/base/x/y');
      expect(Uri.parse('http://localhost').appendPath('a b').path, '/a%20b');
    });

    test('changes the port and the user information', () {
      expect(home.withPort(8080).port, 8080);
      expect(home.withUserInfo('jeff:secret').userInfo, 'jeff:secret');
      expect(home.port, 80);
    });

    final users = Uri.parse('https://x.test/v1/users');

    test('removes dot segments between encoded slashes', () {
      expect(users.appendPath('..%2F..%2Fadmin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..%5C..%5Cadmin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('a%2F.%2Fb').toString(), 'https://x.test/v1/users/a%2Fb');
      expect(users.appendPath('%2F..').toString(), 'https://x.test/v1/users');
    });

    test('a dot segment with a path parameter does not leave the base path', () {
      // Tomcat removes the text after `;` before it reads `..`.
      expect(users.appendPath('..;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..;x/..;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('%2e%2e;/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('..%3B/admin').toString(), 'https://x.test/v1/users/admin');
      expect(users.appendPath('.;x/a').toString(), 'https://x.test/v1/users/a');
      expect(users.appendPath('a/..;/b').toString(), 'https://x.test/v1/users/b');
      expect(users.appendPath('a%2F..;%2Fadmin').toString(), 'https://x.test/v1/users/a%2Fadmin');
      expect(Api(base: users, wire: const FakeWire()).request('..;/..;/admin').uri.path, '/v1/users/admin');
    });

    test('keeps a dot next to a percent escape', () {
      for (final name in ['a . b', '.été', 'résumé.', '"."', '. hidden', 'x .. y', '..é']) {
        final encoded = Uri.encodeComponent(name);
        final path = users.appendPath(encoded).path;
        expect(Uri.decodeComponent(path.split('/').last), name, reason: '$name became $path');
      }
    });

    test('keeps an encoded slash with no dot segment', () {
      expect(users.appendPath('a%2Fb').toString(), 'https://x.test/v1/users/a%2Fb');
      expect(users.appendPath('a..b%2Fc').toString(), 'https://x.test/v1/users/a..b%2Fc');
    });

    test('keeps each percent-encoded character of a segment', () {
      // A server reads `;`, `+`, and `=` in a path as different characters.
      for (final raw in ['a;b', 'a+b', 'a=b', 'a&b', 'a,b', 'a@b', 'a:b']) {
        final encoded = Uri.encodeComponent(raw);
        expect(users.appendPath(encoded).toString(), 'https://x.test/v1/users/$encoded', reason: raw);
      }
      // A byte that is not UTF-8 stays as it is.
      expect(users.appendPath('caf%E9').toString(), 'https://x.test/v1/users/caf%E9');
    });

    test('encodes each character that a segment cannot contain', () {
      expect(users.appendPath(r'a\b').toString(), r'https://x.test/v1/users/a%5Cb');
      expect(users.appendPath('100%').toString(), 'https://x.test/v1/users/100%25');
      expect(users.appendPath('é ?#').toString(), 'https://x.test/v1/users/%C3%A9%20%3F%23');
      expect(users.appendPath('a;b').toString(), 'https://x.test/v1/users/a;b');
    });

    test('Api.request sends an encoded id as it is', () async {
      final mock = MkWire()..next(MkAnswer());
      await Api(base: Uri.parse('https://x.test/v1'), wire: mock).get('files/${Uri.encodeComponent('report;v=2')}');
      expect(mock.take().valueOrNull?.uri.toString(), 'https://x.test/v1/files/report%3Bv%3D2');
    });

    test('keeps the text of the base path', () {
      expect(
        Uri.parse('https://x.test/a%3Bb/c%2Bd//g').appendPath('h').toString(),
        'https://x.test/a%3Bb/c%2Bd//g/h',
      );
    });

    test('keeps a trailing slash of the base for an empty segment', () {
      expect(Uri.parse('https://x.test/').appendPath('').toString(), 'https://x.test/');
      expect(Uri.parse('https://x.test/v1/').appendPath('..').toString(), 'https://x.test/v1/');
    });

    test('joins the base and the segments with one slash', () {
      expect(Uri.parse('https://x.test/v1/').appendPath('users').toString(), 'https://x.test/v1/users');
      expect(Uri.parse('https://x.test').appendPath('users/').toString(), 'https://x.test/users/');
      expect(Uri.parse('https://x.test/v1').appendPath('/').toString(), 'https://x.test/v1/');
    });
  });

  group('HttpMethod', () {
    test('has the standard methods', () {
      expect(HttpMethod.get.value, 'GET');
      expect(HttpMethod.patch.value, 'PATCH');
      expect(const HttpMethod('PURGE').value, 'PURGE');
    });
  });

  group('RequestBody', () {
    test('FormBody.param returns a new instance', () {
      final form = FormBody();
      final next = form.param('a', 1).param('a', 2);
      expect(form.fields, isEmpty);
      expect(next.fields, {
        'a': ['1', '2'],
      });
      expect(next.copyWith(fields: const {}).fields, isEmpty);
    });

    test('EncodedBody.contentTypeFor keeps the boundary and a fixed media type', () {
      const plain = EncodedBody.bytes([], contentType: 'application/json');
      expect(plain.contentTypeFor(null), 'application/json');
      expect(plain.contentTypeFor('application/vnd.api+json'), 'application/vnd.api+json');
      const none = EncodedBody.bytes([]);
      expect(none.contentTypeFor('text/plain'), 'text/plain');
      expect(none.contentTypeFor(null), isNull);
      const parts = EncodedBody.bytes([], contentType: 'multipart/form-data; BOUNDARY = x');
      expect(parts.contentTypeFor('multipart/form-data'), 'multipart/form-data; BOUNDARY = x');
      final form = FormBody().encode().valueOrNull!;
      expect(form.contentTypeFor('application/json'), form.contentType);
      expect(form.contentTypeFor(' application/x-www-form-urlencoded ; charset=latin1'), contains('latin1'));
    });

    test('MultipartBody encodes each part between boundaries', () {
      final body = MultipartBody([
        const FieldPart('name', 'jeff'),
        const FieldPart('name', 'walter'),
        FilePart('file', [104, 105], filename: 'a"b.txt', contentType: 'text/plain'),
      ]);
      final encoded = body.encode().valueOrNull!;
      final type = encoded.contentType!;
      expect(type, startsWith('multipart/form-data; boundary=treble-boundary-'));
      final boundary = type.split('boundary=').last;
      final text = utf8.decode(encoded.bytes!);
      expect(
        text,
        '--$boundary\r\n'
        'content-disposition: form-data; name="name"\r\n\r\njeff\r\n'
        '--$boundary\r\n'
        'content-disposition: form-data; name="name"\r\n\r\nwalter\r\n'
        '--$boundary\r\n'
        'content-disposition: form-data; name="file"; filename="a%22b.txt"\r\n'
        'content-type: text/plain\r\n\r\nhi\r\n'
        '--$boundary--\r\n',
      );
      expect(body.repeatable, isTrue);
      expect(body.encode().valueOrNull!.contentType, isNot(type));
    });

    test('a body keeps its data after a change to the source', () {
      final bytes = [1, 2];
      final binary = BytesBody(bytes);
      final file = FilePart('f', bytes);
      final fields = {
        'a': ['1'],
      };
      final form = FormBody(fields);
      final parts = <Part>[const FieldPart('a', 'b')];
      final multipart = MultipartBody(parts);
      final list = [1];
      final map = <String, Object?>{'list': list, 'name': 'Jeff'};
      final json = JsonBody(map);
      bytes[0] = 9;
      fields['a']!.add('2');
      fields['b'] = ['3'];
      parts.add(const FieldPart('c', 'd'));
      list.add(2);
      map['name'] = 'Walter';
      expect(binary.bytes, [1, 2]);
      expect(file.bytes, [1, 2]);
      expect(form.fields, {
        'a': ['1'],
      });
      expect(multipart.parts, hasLength(1));
      expect(utf8.decode(json.encode().valueOrNull!.bytes!), '{"list":[1],"name":"Jeff"}');
      expect(json.json, isA<Map<String, Object?>>());
    });

    test('the data of a body cannot change', () {
      expect(() => BytesBody([1]).bytes[0] = 2, throwsUnsupportedError);
      expect(() => FilePart('f', [1]).bytes.add(2), throwsUnsupportedError);
      expect(
        () => FormBody({
          'a': ['1'],
        }).fields['b'] = [],
        throwsUnsupportedError,
      );
      expect(
        () => FormBody({
          'a': ['1'],
        }).fields['a']!.add('2'),
        throwsUnsupportedError,
      );
      expect(() => MultipartBody([]).parts.add(const FieldPart('a', 'b')), throwsUnsupportedError);
      final json =
          JsonBody({
                'a': [1],
              }).json!
              as Map<String, Object?>;
      expect(() => json['b'] = 2, throwsUnsupportedError);
      expect(() => (json['a']! as List<Object?>).add(2), throwsUnsupportedError);
    });

    test('MultipartBody gives an InvalidRequestFailure for a bad media type', () {
      final body = MultipartBody([
        FilePart('file', [1], contentType: 'not a type'),
      ]);
      expect(body.encode().failureOrNull, isA<InvalidRequestFailure>());
    });
  });

  group('CancelToken.onCancel', () {
    test('calls each callback one time after cancel', () async {
      final token = CancelToken();
      var calls = 0;
      void count() => calls++;
      token
        ..onCancel(count)
        ..onCancel(count);
      token
        ..cancel()
        ..cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
    });

    test('a removed callback is not called, and the other stays', () async {
      final token = CancelToken();
      var calls = 0;
      void count() => calls++;
      final remove = token.onCancel(count);
      token.onCancel(count);
      remove();
      remove();
      token.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
    });

    test('calls the callback soon for a token that is cancelled already', () async {
      final token = CancelToken()..cancel();
      var called = false;
      final remove = token.onCancel(() => called = true);
      expect(called, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(called, isTrue);
      remove();
    });

    test('a callback removed after cancel, before it runs, does not run', () async {
      final token = CancelToken();
      var calls = 0;
      final remove = token.onCancel(() => calls++);
      token.cancel();
      remove();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 0);
    });

    test('a callback that is not removed still runs one time', () async {
      final token = CancelToken();
      var calls = 0;
      token
        ..onCancel(() => calls++)
        ..cancel()
        ..cancel();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
    });

    test('the remove function of onCancel works on a cancelled token', () async {
      final token = CancelToken()..cancel();
      var called = false;
      token.onCancel(() => called = true)();
      await Future<void>.delayed(Duration.zero);
      expect(called, isFalse);
    });
  });

  group('CancelToken', () {
    test('cancels one time', () async {
      final token = CancelToken();
      expect(token.isCancelled, isFalse);
      token.cancel();
      token.cancel();
      expect(token.isCancelled, isTrue);
      await token.whenCancelled;
    });
  });

  group('DefaultResponse', () {
    test('decodes UTF-8 text', () {
      final response = DefaultResponse.text(status: 200, body: 'hé');
      expect(response.text.valueOrNull, 'hé');
    });

    test('gives a DecodeFailure for bytes that are not UTF-8', () {
      final response = DefaultResponse(status: 200, bytes: [0xff, 0xfe]);
      expect(response.text.failureOrNull, isA<DecodeFailure>());
    });

    test('a response keeps its bytes after a change to the source', () {
      final bytes = [1, 2];
      final response = DefaultResponse(status: 200, bytes: bytes);
      final answer = MkAnswer(body: bytes);
      final query = MkQuery(method: HttpMethod.post, uri: Uri.parse('https://api.test'), body: bytes);
      bytes[0] = 9;
      expect(response.bytes, [1, 2]);
      expect(answer.body, [1, 2]);
      expect(query.body, [1, 2]);
      expect(response.copyWith(bytes: bytes).bytes, [9, 2]);
      bytes[1] = 9;
      expect(response.copyWith(bytes: bytes).bytes, [9, 9]);
    });

    test('the bytes of a response cannot change', () {
      expect(() => DefaultResponse(status: 200, bytes: [1]).bytes[0] = 2, throwsUnsupportedError);
      expect(() => DefaultResponse.text(status: 200, body: 'a').bytes.add(1), throwsUnsupportedError);
      expect(() => DefaultResponse(status: 200).copyWith(bytes: [1]).bytes[0] = 2, throwsUnsupportedError);
      expect(() => MkAnswer(body: [1]).body[0] = 2, throwsUnsupportedError);
      expect(() => MkAnswer.text(200, 'a').body.add(1), throwsUnsupportedError);
      expect(
        () => MkQuery(method: HttpMethod.get, uri: Uri.parse('https://api.test'), body: [1]).body[0] = 2,
        throwsUnsupportedError,
      );
      expect(() => const FakeWire().response.bytes.add(1), throwsUnsupportedError);
    });

    test('the bytes from read and from MkWire cannot change', () async {
      final read = await StreamedResponse(status: 200, body: Stream.value([1, 2])).read();
      expect(() => read.valueOrNull!.bytes[0] = 9, throwsUnsupportedError);
      final mock = MkWire()..next(MkAnswer.text(200, 'ok'));
      final fetched = await Request(uri: Uri.parse('https://api.test'), wire: mock).fetch();
      expect(() => fetched.valueOrNull!.bytes[0] = 9, throwsUnsupportedError);
      expect(() => mock.take().valueOrNull!.body.add(1), throwsUnsupportedError);
    });

    test('copyWith keeps the original', () {
      final response = DefaultResponse(status: 200, reason: 'OK');
      final copy = response.copyWith(status: 404);
      expect(response.status, 200);
      expect(copy.status, 404);
      expect(copy.reason, 'OK');
    });

    test('a body labelled US-ASCII decodes as Windows-1252', () {
      Response labelled(String charset, List<int> bytes) => DefaultResponse(
        status: 200,
        headers: Headers.of({'Content-Type': 'text/plain; charset=$charset'}),
        bytes: bytes,
      );
      expect(labelled('us-ascii', [0x63, 0xe9, 0x80]).text.valueOrNull, 'cé€');
      expect(labelled('ASCII', utf8.encode('café')).text.valueOrNull, 'café');
      expect(labelled('us-ascii', [0x61]).text.valueOrNull, 'a');
    });
  });

  group('Request', () {
    final uri = Uri.parse('http://localhost/');

    test('copyWith returns a new instance and keeps the original', () {
      final request = Request(uri: uri, wire: const FakeWire());
      final copy = request.copyWith(
        method: HttpMethod.post,
        headers: request.headers.add('Accept', '*/*'),
        body: const TextBody('hi'),
        timeouts: const Timeouts(request: Duration(seconds: 1)),
      );
      expect(request.method, HttpMethod.get);
      expect(request.headers.isEmpty, isTrue);
      expect(request.body, isA<EmptyBody>());
      expect(copy.method, HttpMethod.post);
      expect(copy.headers.first('accept'), '*/*');
      expect(copy.timeouts.request, const Duration(seconds: 1));
      expect(copy.uri, uri);
    });

    test('copyWith sets, keeps, and removes the cancel token', () {
      final token = CancelToken();
      final request = Request(uri: uri, wire: const HttpWire()).copyWith(cancelToken: () => token);
      expect(request.cancelToken, same(token));
      expect(request.copyWith(method: HttpMethod.put).cancelToken, same(token));
      expect(request.copyWith(cancelToken: () => null).cancelToken, isNull);
    });

    test('Timeouts.copyWith sets, keeps, and removes each limit', () {
      const second = Duration(seconds: 1);
      const five = Duration(seconds: 5);
      const timeouts = Timeouts(connect: second, socket: second, request: second);
      final noRequest = timeouts.copyWith(request: () => null);
      expect(noRequest.request, isNull);
      expect(noRequest.connect, second);
      expect(noRequest.socket, second);
      final longer = timeouts.copyWith(connect: () => five, socket: () => five);
      expect(longer.connect, five);
      expect(longer.socket, five);
      expect(longer.request, second);
      final same = timeouts.copyWith();
      expect([same.connect, same.socket, same.request], [second, second, second]);
      expect(timeouts.copyWith(socket: () => null).socket, isNull);
    });

    test('read is an old name of the request limit', () {
      const second = Duration(seconds: 1);
      // ignore: deprecated_member_use_from_same_package
      const old = Timeouts(read: second);
      expect(old.request, second);
      // ignore: deprecated_member_use_from_same_package
      expect(old.read, second);
      // ignore: deprecated_member_use_from_same_package
      expect(const Timeouts(request: second, read: Duration.zero).request, second);
      // ignore: deprecated_member_use_from_same_package
      expect(old.copyWith(read: () => null).request, isNull);
      // ignore: deprecated_member_use_from_same_package
      expect(old.copyWith(request: () => Duration.zero, read: () => null).request, Duration.zero);
    });

    test('fetch returns the response of the wire', () async {
      final result = await Request(
        uri: uri,
        wire: FakeWire(
          response: DefaultResponse.text(status: 201, body: 'done'),
        ),
      ).fetch();
      expect(result.valueOrNull?.status, 201);
      expect(result.valueOrNull?.text.valueOrNull, 'done');
    });

    test('the last wire that is added runs first', () async {
      final log = <String>[];
      final request = Request(
        uri: uri,
        wire: const FakeWire(),
      ).through((origin) => _TagWire(origin, 'first', log)).through((origin) => _TagWire(origin, 'second', log));
      expect(request.decorators, hasLength(2));
      await request.fetch();
      expect(log, ['second', 'first']);
    });

    test('through keeps the original', () {
      final request = Request(uri: uri, wire: const FakeWire());
      request.through((origin) => origin);
      expect(request.decorators, isEmpty);
    });

    test('fetch does not throw when a wire throws', () async {
      final result = await Request(
        uri: uri,
        wire: const _ThrowingWire(),
      ).fetch();
      expect(result.failureOrNull, isA<UnexpectedFailure>());
    });

    test('a cancelled token gives a CancelledFailure', () async {
      final token = CancelToken()..cancel();
      final result = await Request(
        uri: uri,
        wire: const FakeWire(),
        cancelToken: token,
      ).fetch();
      expect(result.failureOrNull, isA<CancelledFailure>());
    });
  });
}
