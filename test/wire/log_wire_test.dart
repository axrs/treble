import 'dart:async';

import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';

/// A request to [path] that a fake transport answers with [status].
Request _request(String path, {int status = 200, HttpMethod method = HttpMethod.get, Extras? extras}) => Request(
  uri: Uri.parse('https://x.test/$path?token=SECRET'),
  method: method,
  headers: Headers.of({'Authorization': 'Bearer SECRET'}),
  wire: FakeWire(response: DefaultResponse(status: status)),
  extras: extras ?? const Extras.empty(),
);

final _ignore404 = LogPolicy.ignoreStatus({404}, methods: {HttpMethod.get});

void main() {
  group('VerboseWire options', () {
    test('without options, writes the request and then the result', () async {
      final log = <Object?>[];
      final request = _request('a').through(VerboseWire.decorator(log: log.add));
      final pending = request.fetch();
      expect(log, hasLength(1));
      expect(log.first, startsWith('GET https://x.test/a?token=<hidden>'));
      await pending;
      expect(log, hasLength(2));
      expect(log.last, startsWith('200'));
      expect(log.join(), isNot(contains('SECRET')));
    });

    test('with a policy, writes both messages at the end', () async {
      final log = <Object?>[];
      final pending = _request('a').through(VerboseWire.decorator(log: log.add, policy: _ignore404)).fetch();
      expect(log, isEmpty);
      await pending;
      expect(log, hasLength(2));
      expect(log.first, startsWith('GET https://x.test/a'));
      expect(log.last, startsWith('200'));
    });

    test('with a policy, writes nothing for an ignored result', () async {
      final log = <Object?>[];
      await _request('a', status: 404).through(VerboseWire.decorator(log: log.add, policy: _ignore404)).fetch();
      expect(log, isEmpty);
      await _request(
        'a',
        status: 404,
        method: HttpMethod.post,
      ).through(VerboseWire.decorator(log: log.add, policy: _ignore404)).fetch();
      expect(log, hasLength(2));
    });

    test('announce writes a start line and one end message with an id', () async {
      final log = <Object?>[];
      final pending = _request('a').through(VerboseWire.decorator(log: log.add, announce: true)).fetch();
      expect(log, hasLength(1));
      final id = RegExp(r'^#(\d+) → GET https://x.test/a\?token=<hidden>$').firstMatch('${log.first}')?[1];
      expect(id, isNotNull);
      await pending;
      expect(log, hasLength(2));
      expect(log.last, startsWith('#$id ← 200'));
      expect(log.last, allOf(contains('GET https://x.test/a'), contains('Authorization: <hidden>')));
    });

    test('announce with a policy closes an ignored request with a short line', () async {
      final log = <Object?>[];
      await _request(
        'a',
        status: 404,
      ).through(VerboseWire.decorator(log: log.add, policy: _ignore404, announce: true)).fetch();
      expect(log, hasLength(2));
      expect(log.last, matches(RegExp(r'^#\d+ ← 404 .* not logged \(\d+ ms\)$')));
    });

    test('the request rule of a policy suppresses the start line', () async {
      final log = <Object?>[];
      await _request('health')
          .through(
            VerboseWire.decorator(
              log: log.add,
              policy: LogPolicy.skip((r) => r.uri.path.endsWith('/health')),
              announce: true,
            ),
          )
          .fetch();
      expect(log, isEmpty);
    });

    test('LogMode.never writes nothing, also without a policy', () async {
      final log = <Object?>[];
      await _request(
        'a',
        extras: Extras.of(logMode, LogMode.never),
      ).through(VerboseWire.decorator(log: log.add, announce: true)).fetch();
      expect(log, isEmpty);
    });

    test('LogMode.always skips the policy', () async {
      final log = <Object?>[];
      await _request(
        'a',
        status: 404,
        extras: Extras.of(logMode, LogMode.always),
      ).through(VerboseWire.decorator(log: log.add, policy: _ignore404)).fetch();
      expect(log, hasLength(2));
      expect(log.last, startsWith('404'));
    });

    test('trace adds the spans to the end message', () async {
      final log = <Object?>[];
      await _request(
        'a',
      ).through(UserAgentWire.decorator()).through(VerboseWire.decorator(log: log.add, trace: true)).fetch();
      expect(log.last, contains('trace:\n  UserAgentWire'));
      expect(log.last, contains('\n    FakeWire'));
    });

    test('parallel requests get different ids', () async {
      final log = <String>[];
      final wire = VerboseWire.decorator(log: (m) => log.add('$m'), announce: true);
      await Future.wait([_request('a').through(wire).fetch(), _request('b').through(wire).fetch()]);
      final ids = log.map((m) => RegExp(r'^#(\d+)').firstMatch(m)![1]).toSet();
      expect(ids, hasLength(2));
      for (final id in ids) {
        expect(log.where((m) => m.startsWith('#$id ')), hasLength(2));
      }
    });

    test('a policy rule that throws logs the request', () async {
      final log = <Object?>[];
      await _request('a')
          .through(
            VerboseWire.decorator(
              log: log.add,
              policy: LogPolicy(request: (_) => throw StateError('x'), result: (_) => throw StateError('y')),
            ),
          )
          .fetch();
      expect(log, hasLength(2));
    });
  });

  group('LogWire', () {
    test('gives one entry with the request, the result, and the time', () async {
      final entries = <LogEntry>[];
      final result = await _request('a').through(LogWire.decorator(sink: entries.add)).fetch();
      expect(result.valueOrNull?.status, 200);
      expect(entries, hasLength(1));
      final entry = entries.single;
      expect(entry.status, 200);
      expect(entry.failure, isNull);
      expect(entry.id, isNotNull);
      expect(entry.trace, isNull);
      expect(entry.request.uri.path, '/a');
    });

    test('describe hides secrets', () async {
      final entries = <LogEntry>[];
      await _request('a').through(LogWire.decorator(sink: entries.add)).fetch();
      final text = entries.single.describe();
      expect(text, startsWith('#${entries.single.id} 200'));
      expect(text, isNot(contains('SECRET')));
    });

    test('obeys the policy and the log mode', () async {
      final entries = <LogEntry>[];
      final wire = LogWire.decorator(sink: entries.add, policy: _ignore404);
      await _request('a', status: 404).through(wire).fetch();
      await _request('a', extras: Extras.of(logMode, LogMode.never)).through(wire).fetch();
      expect(entries, isEmpty);
      await _request('a', status: 404, extras: Extras.of(logMode, LogMode.always)).through(wire).fetch();
      expect(entries.single.status, 404);
    });

    test('ignores the failures of a type', () async {
      final entries = <LogEntry>[];
      final wire = LogWire.decorator(
        sink: entries.add,
        policy: LogPolicy.ignoreFailures({CancelledFailure}) & LogPolicy.ignoreStatus({404}),
      );
      await Request(
        uri: Uri.parse('https://x.test/'),
        wire: FakeWire.handler((_) => const Err(CancelledFailure('stop'))),
      ).through(wire).fetch();
      await _request('a', status: 404).through(wire).fetch();
      expect(entries, isEmpty);
      await Request(
        uri: Uri.parse('https://x.test/'),
        wire: FakeWire.handler((_) => const Err(TimeoutFailure('slow'))),
      ).through(wire).fetch();
      expect(entries.single.failure, isA<TimeoutFailure>());
    });

    test('records a trace with the log id in each span', () async {
      final entries = <LogEntry>[];
      await _request(
        'a',
      ).through(UserAgentWire.decorator()).through(LogWire.decorator(sink: entries.add, trace: true)).fetch();
      final entry = entries.single;
      expect(entry.trace?.map((s) => s.wire), ['UserAgentWire', 'FakeWire']);
      expect(entry.trace?.map((s) => s.id), everyElement(entry.id));
    });

    test('an error of the sink does not change the result', () async {
      final result = await _request('a').through(LogWire.decorator(sink: (_) => throw StateError('x'))).fetch();
      expect(result.valueOrNull?.status, 200);
    });

    test('gives an entry for a stream', () async {
      final entries = <LogEntry>[];
      final result = await _request('a').through(LogWire.decorator(sink: entries.add)).stream();
      await result.valueOrNull?.discard();
      expect(entries.single.status, 200);
      expect(entries.single.describe(), contains('<stream>'));
    });

    test('Api extras turn off the log for each request', () async {
      final entries = <LogEntry>[];
      final api = Api(
        base: Uri.parse('https://x.test/'),
        wire: const FakeWire(),
      ).through(LogWire.decorator(sink: entries.add));
      await api.copyWith(extras: Extras.of(logMode, LogMode.never)).get('a');
      expect(entries, isEmpty);
      await api.get('a');
      expect(entries, hasLength(1));
    });
  });
}
