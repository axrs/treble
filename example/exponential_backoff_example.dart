import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// Sends a request to a local mock server that fails three times, and
/// prints the time of each attempt.
///
/// The `BackoffWire` increases the delay after each attempt, and adds a
/// random jitter to each delay.
Future<void> main() async {
  final container = MkServerContainer()
    ..next(MkAnswer(status: 503, reason: 'Busy'), count: 3)
    ..next(MkAnswer.text(200, 'done'));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final clock = Stopwatch()..start();
  final result = await Request(uri: home, wire: const HttpWire())
      // This wire is nearest to the transport. It logs each attempt.
      .through(
        VerboseWire.decorator(
          log: (message) => print(
            '${clock.elapsedMilliseconds} ms: '
            '${'$message'.split('\n').first}',
          ),
        ),
      )
      // The delays are 100 ms, 200 ms, and 400 ms. Each delay gets a
      // random time from zero to 50 ms.
      .through(
        BackoffWire.decorator(
          delay: const Duration(milliseconds: 100),
          maxDelay: const Duration(seconds: 2),
          jitter: const Duration(milliseconds: 50),
        ),
      )
      .fetch();

  print('Result: ${result.valueOrNull?.text.valueOrNull}');
  print('Queries: ${container.queries}');
  await container.stop();
}
