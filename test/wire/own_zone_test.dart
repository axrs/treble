import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

/// Runs [body] in a zone that keeps its microtasks in a queue. Then it runs the
/// queue until it is empty. It does not go back to the event loop.
///
/// Test zones, for example the zones of `fakeAsync` and `testWidgets`, do the
/// same. Such a zone does not run a future of the root zone, for example the
/// cancel of a stream at its end. Thus a wire that waits for that future does
/// not complete in such a zone.
void runInOwnZone(void Function() body) {
  final queue = <void Function()>[];
  runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      scheduleMicrotask: (self, parent, zone, task) => queue.add(() => zone.runGuarded(task)),
    ),
  );
  while (queue.isNotEmpty) {
    queue.removeAt(0)();
  }
}

Request _request(WireDecorator decorator) => Request(
  uri: Uri.parse('https://example.test/a'),
  wire: FakeWire(response: DefaultResponse.text(status: 200, body: 'hello')),
).through(decorator);

void main() {
  group('a wire that wraps the body stream completes in a zone with its own microtasks', () {
    final decorators = <String, WireDecorator>{
      'BodyLimitWire': BodyLimitWire.decorator(maxBytes: 100),
      'OneMinuteWire': OneMinuteWire.decorator(limit: const Duration(minutes: 1)),
    };

    for (final MapEntry(key: name, value: decorator) in decorators.entries) {
      test('$name: fetch', () {
        Result<Response>? result;
        runInOwnZone(() => _request(decorator).fetch().then((r) => result = r));
        expect(result?.valueOrNull?.text.valueOrNull, 'hello');
      });

      test('$name: stream and read', () {
        Result<Response>? result;
        runInOwnZone(() => _request(decorator).stream().flatMap((reply) => reply.read()).then((r) => result = r));
        expect(result?.valueOrNull?.text.valueOrNull, 'hello');
      });
    }

    test('BodyLimitWire: a body over the limit', () {
      Result<Response>? result;
      runInOwnZone(
        () => _request(BodyLimitWire.decorator(maxBytes: 2)).stream().flatMap((r) => r.read()).then((r) => result = r),
      );
      expect(result?.failureOrNull, isA<BodyTooLargeFailure>());
    });
  });
}
