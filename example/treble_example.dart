import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// Sends a request to a local mock server and prints the result.
Future<void> main() async {
  final container = MkServerContainer()
    ..next(MkAnswer(status: 503, reason: 'Busy'))
    ..next(MkAnswer.text(200, '{"name": "Jeff"}'));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final result = await Request(
    uri: home.appendPath('users').queryParam('id', 1),
    headers: Headers.of({'Accept': 'application/json'}),
    wire: const HttpWire(),
  ).through(UserAgentWire.new).through(RetryWire.new).fetch();

  switch (result) {
    case Ok(:final value):
      print('Status: ${value.status}');
      print('JSON: ${value.json.json().valueOrNull}');
    case Err(:final failure):
      print('Failure: ${failure.message}');
  }
  print('Queries: ${container.queries}');
  await container.stop();
}
