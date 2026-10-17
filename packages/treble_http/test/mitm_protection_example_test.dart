import 'dart:async';

import 'package:test/test.dart';

import '../example/mitm_protection_example.dart' as example;

void main() {
  test('the MITM example gives the token only to the unpinned person in the middle', () async {
    final lines = <String>[];
    await runZoned(
      () => example.run(Uri.base.resolve('../../test/fixtures/')),
      zoneSpecification: ZoneSpecification(print: (_, _, _, line) => lines.add(line)),
    );
    expect(lines, [
      '1. Your server: Ok 200: hello from api',
      '2. An http address: refused: InsecureRequestFailure',
      matches(RegExp(r'^3\. A redirect to http: not followed: 302 to http://127\.0\.0\.1:\d+/new$')),
      '4a. A person in the middle, without pins: Ok 200: hello from interceptor',
      '4b. A person in the middle, with pins: refused: ConnectionFailure',
      '5a. A shared client with pins, your server: Ok 200: hello from api',
      '5b. A shared client with pins, a person in the middle: refused: ConnectionFailure',
      '',
      'The interceptor read these tokens: [Bearer SECRET]',
      'The plain server read these tokens: []',
    ]);
  });
}
