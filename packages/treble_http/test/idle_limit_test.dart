import 'dart:async';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:treble_http/src/idle_limit.dart';

void main() {
  group('partsOf', () {
    test('gives views of one Uint8List, also for a list that is not one', () async {
      final bytes = List<int>.generate(150000, (i) => i % 256);
      final parts = await partsOf(bytes).toList();
      expect(parts.map((part) => part.length), [65536, 65536, 18928]);
      expect(parts, everyElement(isA<Uint8List>()));
      final buffers = parts.map((part) => (part as Uint8List).buffer).toSet();
      expect(buffers, hasLength(1));
      expect(parts.expand((part) => part).toList(), bytes);
    });

    test('does not copy a Uint8List', () async {
      final bytes = Uint8List(70000);
      final parts = await partsOf(bytes).toList();
      bytes[0] = 9;
      bytes[69999] = 8;
      expect(parts.first.first, 9);
      expect(parts.last.last, 8);
    });

    test('gives no part for no bytes', () async {
      expect(await partsOf(const []).toList(), isEmpty);
    });
  });

  group('IdleLimit', () {
    const limit = Duration(milliseconds: 100);

    test('ends after the limit with no touch', () async {
      var ended = 0;
      final watch = Stopwatch()..start();
      final done = Completer<void>();
      IdleLimit(limit, () {
        ended++;
        done.complete();
      }).touch();
      await done.future;
      expect(watch.elapsed, greaterThanOrEqualTo(limit));
      expect(ended, 1);
    });

    test('each touch starts the time again', () async {
      var ended = false;
      final idle = IdleLimit(limit, () => ended = true)..touch();
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        idle.touch();
      }
      expect(ended, isFalse);
      idle.stop();
    });

    test('does not end while it is stopped', () async {
      var ended = false;
      IdleLimit(limit, () => ended = true)
        ..touch()
        ..stop();
      await Future<void>.delayed(limit * 2);
      expect(ended, isFalse);
    });
  });
}
