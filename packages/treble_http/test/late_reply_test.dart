import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:treble_http/treble_http.dart';

/// A client that ignores an abort and gives its reply after [delay].
final class _SlowClient extends http.BaseClient {
  _SlowClient(this.delay);

  final Duration delay;
  final released = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await Future<void>.delayed(delay);
    final body = StreamController<List<int>>(
      onCancel: () {
        if (!released.isCompleted) released.complete();
      },
    )..add([1, 2, 3]);
    return http.StreamedResponse(body.stream, 200);
  }
}

void main() {
  final uri = Uri.parse('https://api.test/a');

  test('HttpWire.unchecked releases a reply that arrives after a cancel', () async {
    final client = _SlowClient(const Duration(milliseconds: 50));
    final token = CancelToken();
    final pending = Request(
      uri: uri,
      wire: HttpWire.unchecked(client: client),
      cancelToken: token,
    ).fetch();
    Timer(const Duration(milliseconds: 10), token.cancel);
    expect((await pending).failureOrNull, isA<CancelledFailure>());
    await client.released.future.timeout(const Duration(seconds: 2));
  });

  test('HttpWire.unchecked releases a reply that arrives after the read time limit', () async {
    final client = _SlowClient(const Duration(milliseconds: 50));
    final result = await Request(
      uri: uri,
      wire: HttpWire.unchecked(client: client),
      timeouts: const Timeouts(request: Duration(milliseconds: 10)),
    ).fetch();
    expect(result.failureOrNull, isA<TimeoutFailure>());
    await client.released.future.timeout(const Duration(seconds: 2));
  });

  test('HttpWire.unchecked gives a reply that arrives in time', () async {
    final client = _SlowClient(Duration.zero);
    final result = await Request(
      uri: uri,
      wire: HttpWire.unchecked(client: client),
    ).stream();
    expect(result.valueOrNull?.status, 200);
    expect(client.released.isCompleted, isFalse);
    await result.valueOrNull!.discard();
  });
}
