import 'package:test/test.dart';
import 'package:treble/treble.dart';

void main() {
  group('RestResponse status', () {
    final created = RestResponse(DefaultResponse(status: 201));
    final conflict = RestResponse(DefaultResponse(status: 409));

    StatusFailure failureOf(Result<Object?> result) => result.failureOrNull! as StatusFailure;

    test('assertStatus gives a StatusFailure with the status', () {
      expect(created.assertStatus(201).valueOrNull, same(created));
      final failure = failureOf(conflict.assertStatus(201));
      expect(failure, isA<AssertionFailure>());
      expect(failure.status, 409);
      expect(failure.statusClass, StatusClass.clientError);
      expect(failure.expected, '<201>');
      expect(failure.response, same(conflict));
      expect(failure.retryable, isFalse);
      expect(failure.message, contains('409'));
    });

    test('assertStatusIn accepts each status in the set', () {
      expect(created.assertStatusIn({200, 201}).valueOrNull, same(created));
      final failure = failureOf(conflict.assertStatusIn({200, 201}));
      expect(failure.status, 409);
      expect(failure.expected, allOf(contains('200'), contains('201')));
    });

    test('assertStatusThat uses a matcher', () {
      expect(created.assertStatusThat(inInclusiveRange(200, 299)).valueOrNull, same(created));
      final failure = failureOf(conflict.assertStatusThat(inInclusiveRange(200, 299)));
      expect(failure.expected, contains('200'));
    });

    test('assertSuccess accepts each 2xx status', () {
      expect(created.assertSuccess().valueOrNull, same(created));
      expect(failureOf(conflict.assertSuccess()).status, 409);
    });

    test('a switch selects a StatusFailure by status', () {
      final pathway = switch (conflict.assertStatus(201)) {
        Err(failure: StatusFailure(status: 409)) => 'conflict',
        Err() => 'failure',
        Ok() => 'created',
      };
      expect(pathway, 'conflict');
    });
  });

  group('RestResponse dispatch', () {
    Result<String> run(int status, {StatusHandler<String>? otherwise}) =>
        RestResponse(DefaultResponse(status: status)).dispatch<String>(
          statuses: {201: (r) => const Ok('created'), 409: (r) => Ok('conflict ${r.status}')},
          classes: {StatusClass.clientError: (r) => Ok('client ${r.status}')},
          otherwise: otherwise,
        );

    test('selects the handler for the status first', () {
      expect(run(201).valueOrNull, 'created');
      expect(run(409).valueOrNull, 'conflict 409');
    });

    test('selects the handler for the status class next', () {
      expect(run(422).valueOrNull, 'client 422');
    });

    test('selects otherwise last', () {
      expect(run(503, otherwise: (r) => const Ok('other')).valueOrNull, 'other');
    });

    test('gives a StatusFailure if no handler is found', () {
      final failure = run(503).failureOrNull! as StatusFailure;
      expect(failure.status, 503);
      expect(failure.expected, '<201> or <409> or clientError');
    });

    test('gives the failure of the handler', () {
      final result = RestResponse(DefaultResponse(status: 201)).dispatch<int>(
        statuses: {201: (r) => const Err(DecodeFailure('bad'))},
      );
      expect(result.failureOrNull, isA<DecodeFailure>());
    });
  });

  group('JsonResponse', () {
    test('decode changes the JSON value with a decoder', () {
      final json = JsonResponse(DefaultResponse.text(status: 200, body: '{"id": 7}'));
      Result<int> id(Object? value) => switch (value) {
        {'id': final int id} => Ok(id),
        _ => const Err(DecodeFailure('no id')),
      };
      expect(json.decode(id).valueOrNull, 7);
      final other = JsonResponse(DefaultResponse.text(status: 200, body: '{"name": "x"}'));
      expect(other.decode(id).failureOrNull?.message, 'no id');
      final broken = JsonResponse(DefaultResponse.text(status: 200, body: '{'));
      expect(broken.decode(id).failureOrNull, isA<DecodeFailure>());
    });
  });
}
