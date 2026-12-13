import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

/// A wire that waits [pause] and then calls its origin.
final class _SlowWire implements NamedWire {
  const _SlowWire(this.origin, this.pause);

  final Wire origin;
  final Duration pause;

  @override
  String get name => 'Slow';

  @override
  Future<Result<Response>> send(Request request) async {
    await Future<void>.delayed(pause);
    return origin.send(request);
  }
}

void main() {
  group('Extras', () {
    const tenant = Extra<String>('tenant');
    const count = Extra<int>('count');

    test('gets a value by its key', () {
      final extras = Extras.of(tenant, 'a').put(count, 2);
      expect(extras.get(tenant), 'a');
      expect(extras.get(count), 2);
      expect(const Extras.empty().get(tenant), isNull);
    });

    test('put and remove do not change the original', () {
      final first = Extras.of(tenant, 'a');
      final second = first.put(tenant, 'b').remove(count);
      expect(first.get(tenant), 'a');
      expect(second.get(tenant), 'b');
      expect(second.remove(tenant).isEmpty, isTrue);
    });

    test('merge gives the values of the other set priority', () {
      final merged = Extras.of(tenant, 'api').put(count, 1).merge(Extras.of(tenant, 'call'));
      expect(merged.get(tenant), 'call');
      expect(merged.get(count), 1);
    });

    test('a request copy keeps its extras', () {
      final request = Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
        extras: Extras.of(tenant, 'a'),
      );
      expect(request.copyWith(method: HttpMethod.post).extras.get(tenant), 'a');
    });

    test('an Api merges its extras with the extras of a call', () async {
      Extras? seen;
      final api = Api(
        base: Uri.parse('https://x.test/'),
        wire: FakeWire.handler((request) {
          seen = request.extras;
          return Ok(DefaultResponse(status: 200));
        }),
        extras: Extras.of(tenant, 'api').put(count, 1),
      );
      await api.get('users', extras: Extras.of(tenant, 'call'));
      expect(seen?.get(tenant), 'call');
      expect(seen?.get(count), 1);
      expect(api.request('users').extras.get(tenant), 'api');
    });
  });

  group('Trace', () {
    test('records nothing without a trace', () async {
      final trace = Trace();
      final result = await Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
      ).through(UserAgentWire.decorator()).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(trace.spans, isEmpty);
    });

    test('records a span for each wire, outer wire first', () async {
      final trace = Trace();
      await Request(
            uri: Uri.parse('https://x.test/'),
            wire: const FakeWire(),
            extras: Extras.of(traceKey, trace),
          )
          .through(UserAgentWire.decorator())
          .through((origin) => _SlowWire(origin, const Duration(milliseconds: 30)))
          .fetch();
      final spans = trace.spans;
      expect(spans.map((s) => s.wire), ['Slow', 'UserAgentWire', 'FakeWire']);
      expect(spans.map((s) => s.depth), [0, 1, 2]);
      expect(spans.map((s) => s.outcome), everyElement('200'));
      expect(spans.first.total, greaterThanOrEqualTo(const Duration(milliseconds: 30)));
      expect(spans.first.self, greaterThanOrEqualTo(const Duration(milliseconds: 25)));
      expect(spans[1].total, lessThan(spans.first.total));
    });

    test('records a span for each retry attempt', () async {
      final trace = Trace();
      var calls = 0;
      await Request(
        uri: Uri.parse('https://x.test/'),
        wire: FakeWire.handler(
          (_) => ++calls == 1 ? const Err(TimeoutFailure('slow')) : Ok(DefaultResponse(status: 200)),
        ),
        extras: Extras.of(traceKey, trace),
      ).through(RetryWire.decorator(delay: Duration.zero)).fetch();
      expect(trace.spans.map((s) => '${s.depth} ${s.wire} ${s.outcome}'), [
        '0 RetryWire 200',
        '1 FakeWire TimeoutFailure',
        '1 FakeWire 200',
      ]);
    });

    test('does not probe a wire twice if a decorator returns its origin', () async {
      final trace = Trace();
      await Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
        extras: Extras.of(traceKey, trace),
      ).through((origin) => origin).fetch();
      expect(trace.spans.map((s) => s.wire), ['FakeWire']);
    });

    test('gives each span to onSpan when it ends, with the log id', () async {
      final seen = <String>[];
      final trace = Trace(onSpan: (span) => seen.add('${span.id} ${span.wire}'));
      await Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
        extras: Extras.of(traceKey, trace).put(logId, 7),
      ).through(UserAgentWire.decorator()).fetch();
      expect(seen, ['7 FakeWire', '7 UserAgentWire']);
    });

    test('ignores an error of onSpan', () async {
      final trace = Trace(onSpan: (_) => throw StateError('broken'));
      final result = await Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
        extras: Extras.of(traceKey, trace),
      ).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(trace.spans, hasLength(1));
    });

    test('records a span for a stream', () async {
      final trace = Trace();
      final result = await Request(
        uri: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
        extras: Extras.of(traceKey, trace),
      ).through(UserAgentWire.decorator()).stream();
      await result.valueOrNull?.discard();
      expect(trace.spans.map((s) => s.outcome), ['200', '200']);
    });
  });
}
