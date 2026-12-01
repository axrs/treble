import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

import '../../example/exponential_backoff_example.dart' as backoff;

void main() {
  final base = Uri.parse('https://api.test');

  test('the example BackoffWire removes its cancel listener after each pause', () async {
    // CancelToken binds each listener to the zone of the call. A listener
    // that stays on the token runs in this zone when the token is cancelled.
    var runs = 0;
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        run: <R>(self, parent, zone, f) {
          runs++;
          return parent.run(zone, f);
        },
        runUnary: <R, T>(self, parent, zone, f, T arg) {
          runs++;
          return parent.runUnary(zone, f, arg);
        },
      ),
    );
    final token = CancelToken();
    final mock = MkWire()
      ..next(MkAnswer(status: 503), count: 3)
      ..next(MkAnswer());
    final result = await zone.run(
      () => Request(
        uri: base,
        wire: mock,
        cancelToken: token,
      ).through((origin) => backoff.BackoffWire(origin, delay: const Duration(milliseconds: 1))).fetch(),
    );
    expect(result.valueOrNull?.status, 200);
    final before = runs;
    token.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(runs - before, 0, reason: 'a pause left a listener on the token');
  });
}
