import 'package:test/test.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';

void main() {
  final base = Uri.parse('https://api.test/v1');

  group('matchers', () {
    MkQuery query(String body) => MkQuery(method: HttpMethod.post, uri: base, body: body.codeUnits);

    test('hasJson matches the decoded body and refuses text that is not JSON', () {
      expect(query('{"a": [1, 2]}'), hasJson({'a': [1, 2]}));
      expect(query('{"a": 1}'), hasJson(containsPair('a', 1)));
      expect(query('not json'), isNot(hasJson(anything)));
    });

    test('hasRoute matches the method and the path', () {
      expect(query(''), hasRoute(HttpMethod.post, '/v1'));
      expect(query(''), isNot(hasRoute('GET', '/v1')));
      expect(query(''), hasRoute('POST', startsWith('/v')));
    });
  });
}
