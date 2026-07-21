import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:treble_http/treble_http.dart';

final class _ReversedBody extends RequestBody {
  const _ReversedBody(this.text, {this.fail = false});

  final String text;
  final bool fail;

  @override
  Result<EncodedBody> encode() => fail
      ? const Err(InvalidRequestFailure('The text cannot be encoded.'))
      : Ok(
          EncodedBody.bytes(
            utf8.encode(text.split('').reversed.join()),
            contentType: 'application/x-reversed',
          ),
        );
}

final class _OneTimeBody extends RequestBody {
  const _OneTimeBody();

  @override
  bool get repeatable => false;

  @override
  Result<EncodedBody> encode() => throw StateError('used');
}

void main() {
  final home = Uri.parse('http://localhost/');

  group('HttpWire body encoding', () {
    late http.Request seen;
    final wire = HttpWire.unchecked(
      client: MockClient((request) async {
        seen = request;
        return http.Response('ok', 201, reasonPhrase: 'Created');
      }),
    );

    Future<Result<Response>> send(RequestBody body, {Headers? headers}) =>
        Request(
          uri: home,
          method: HttpMethod.post,
          body: body,
          headers: headers ?? const Headers.empty(),
          wire: wire,
        ).fetch();

    test('maps the reply to a response', () async {
      final response = (await send(const EmptyBody())).valueOrNull!;
      expect(response.status, 201);
      expect(response.reason, 'Created');
      expect(response.text.valueOrNull, 'ok');
      expect(seen.method, 'POST');
      expect(seen.bodyBytes, isEmpty);
    });

    test('sends text as UTF-8', () async {
      await send(const TextBody('hé'));
      expect(seen.bodyBytes, utf8.encode('hé'));
      expect(seen.headers['content-type'], startsWith('text/plain'));
    });

    test('sends bytes and joins header values', () async {
      await send(
        BytesBody([1, 2, 3]),
        headers: Headers.of({
          'Accept': ['a', 'b'],
          'Content-Type': 'application/x-test',
        }),
      );
      expect(seen.bodyBytes, [1, 2, 3]);
      expect(seen.headers['accept'], 'a, b');
      expect(seen.headers['content-type'], 'application/x-test');
    });

    test('sends JSON', () async {
      await send(
        JsonBody({
          'a': [1, 2],
        }),
      );
      expect(jsonDecode(seen.body), {
        'a': [1, 2],
      });
      expect(seen.headers['content-type'], startsWith('application/json'));
    });

    test('sends form fields', () async {
      await send(FormBody().param('a', 'x y').param('a', '&'));
      expect(seen.body, 'a=x+y&a=%26');
      expect(
        seen.headers['content-type'],
        startsWith('application/x-www-form-urlencoded'),
      );
    });

    test('sends a stream', () async {
      await send(
        StreamBody(
          Stream.fromIterable([
            [1],
            [2, 3],
          ]),
          length: 3,
        ),
      );
      expect(seen.bodyBytes, [1, 2, 3]);
    });

    test('sends a body type that the caller defines', () async {
      await send(const _ReversedBody('abc'));
      expect(seen.body, 'cba');
      expect(seen.headers['content-type'], 'application/x-reversed');
      await send(
        const _ReversedBody('abc'),
        headers: Headers.of({'Content-Type': 'application/x-other'}),
      );
      expect(seen.headers['content-type'], 'application/x-other');
    });

    test('gives the failure of a body type that the caller defines', () async {
      final failed = await send(const _ReversedBody('abc', fail: true));
      expect(failed.failureOrNull?.message, 'The text cannot be encoded.');
      final thrown = await send(const _OneTimeBody());
      expect(thrown.failureOrNull, isA<InvalidRequestFailure>());
      expect(thrown.failureOrNull?.cause, isA<StateError>());
    });

    test('sends multipart parts with a boundary', () async {
      await send(
        MultipartBody([
          const FieldPart('name', 'jeff'),
          const FieldPart('name', 'walter'),
          FilePart('file', [104, 105], filename: 'a.txt'),
        ]),
      );
      final type = seen.headers['content-type']!;
      expect(type, startsWith('multipart/form-data; boundary='));
      final boundary = type.split('boundary=').last;
      final body = latin1.decode(seen.bodyBytes);
      expect(body, contains('--$boundary'));
      expect(body, contains('name="name"\r\n\r\njeff'));
      expect(body, contains('walter'));
      expect(body, contains('filename="a.txt"'));
      expect(body, contains('\r\n\r\nhi\r\n'));
    });

    test('gives an InvalidRequestFailure for bad data', () async {
      final json = await send(JsonBody(Object()));
      expect(json.failureOrNull, isA<InvalidRequestFailure>());
      final relative = await Request(uri: Uri.parse('/a'), wire: wire).fetch();
      expect(relative.failureOrNull, isA<InvalidRequestFailure>());
    });
  });

  group('HttpWire failure mapping', () {
    test('maps a client error to a ConnectionFailure', () async {
      final wire = HttpWire.unchecked(
        client: MockClient((_) => throw http.ClientException('down')),
      );
      final result = await Request(uri: home, wire: wire).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
      expect(result.failureOrNull?.message, 'down');
    });

    test('maps an abort error from send and from the stream', () async {
      final fromSend = HttpWire.unchecked(
        client: MockClient((_) => throw http.RequestAbortedException()),
      );
      final fromStream = HttpWire.unchecked(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.error(http.RequestAbortedException()),
            200,
          ),
        ),
      );
      for (final wire in [fromSend, fromStream]) {
        final result = await Request(uri: home, wire: wire).fetch();
        expect(result.failureOrNull, isA<CancelledFailure>());
      }
    });

    test('a cancelled token prevents the dispatch', () async {
      var calls = 0;
      final wire = HttpWire.unchecked(
        client: MockClient((_) async {
          calls++;
          return http.Response('', 200);
        }),
      );
      final token = CancelToken()
        ..cancel()
        ..cancel();
      final result = await Request(
        uri: home,
        wire: wire,
        cancelToken: token,
      ).fetch();
      expect(result.failureOrNull, isA<CancelledFailure>());
      expect(calls, 0);
    });

    test('returns immediately for a client that ignores aborts', () async {
      final release = Completer<void>();
      final wire = HttpWire.unchecked(
        client: MockClient((_) async {
          await release.future;
          return http.Response('', 200);
        }),
      );
      final token = CancelToken();
      final pending = Request(
        uri: home,
        wire: wire,
        cancelToken: token,
      ).fetch();
      token.cancel();
      final result = await pending.timeout(const Duration(seconds: 2));
      expect(result.failureOrNull, isA<CancelledFailure>());
      release.complete();
    });

    test('a refused connection gives a ConnectionFailure', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final result = await Request(
        uri: Uri.parse('http://127.0.0.1:$port/'),
        wire: const HttpWire(),
      ).fetch();
      expect(result.failureOrNull, isA<ConnectionFailure>());
    });
  });

  group('SharedClient', () {
    test('creates one client and makes a new one after close', () async {
      var created = 0;
      final shared = SharedClient(
        create: () {
          created++;
          return AbortableClient();
        },
      );
      expect(created, 0);
      expect(shared.client, same(shared.client));
      expect(created, 1);
      await shared.close();
      shared.client;
      expect(created, 2);
      await shared.close();
    });
  });
}
