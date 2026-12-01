import 'package:dio/dio.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_dio/treble_dio.dart';

/// Sends requests to a local mock server through Dio.
///
/// One Dio client sends all requests. A Dio interceptor adds a header. The
/// Treble wires and views work as with the default transport.
Future<void> main() async {
  final container = MkServerContainer()
    ..next(MkAnswer(status: 503, reason: 'Busy'))
    ..next(MkAnswer.text(200, '{"name": "Jeff"}'));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final client = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.headers['x-client'] = 'dio';
          handler.next(options);
        },
      ),
    );
  final base = Request(
    uri: home,
    wire: DioWire(client: client),
  );

  final name = await base
      .copyWith(uri: home.appendPath('users').queryParam('id', 1))
      .through(UserAgentWire.decorator(agent: 'Example/1.0'))
      .through(RetryWire.decorator(delay: const Duration(milliseconds: 50)))
      .fetch()
      .andThen((r) => r.rest.assertStatus(200))
      .andThen(
        (r) => r.json.decode(
          (json) => switch (json) {
            {'name': final String name} => Ok(name),
            _ => const Err<String>(DecodeFailure('The body has no name.')),
          },
        ),
      );

  switch (name) {
    case Ok(:final value):
      print('Name: $value');
    case Err(:final failure):
      print('Failure: $failure');
  }
  print('Queries: ${container.queries}');
  print('Header: ${container.take().valueOrNull?.headers.first('x-client')}');
  client.close();
  await container.stop();
}
