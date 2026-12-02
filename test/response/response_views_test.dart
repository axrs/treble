import 'dart:convert';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  late MkServerContainer container;

  setUp(() => container = MkServerContainer());
  tearDown(() => container.stop());

  Future<Response> fetch(MkAnswer answer) async {
    container.next(answer);
    final home = (await container.start()).valueOrNull!;
    return (await Request(uri: home, wire: const HttpWire()).fetch()).valueOrNull!;
  }

  group('RestResponse', () {
    test('passes correct assertions and keeps the data', () async {
      final response = await fetch(
        MkAnswer.text(
          200,
          'hello, world!',
        ).copyWith(headers: Headers.of({'X-Kind': 'test'})),
      );
      final rest = response.rest;
      expect(rest.assertStatus(200).valueOrNull, same(rest));
      expect(rest.assertBody(contains('world')).valueOrNull, same(rest));
      expect(rest.assertHeader('x-kind', equals(['test'])).valueOrNull, rest);
      expect(rest.assertBinary(hasLength(13)).valueOrNull, same(rest));
      expect(rest.status, response.status);
      expect(rest.bytes, response.bytes);
      expect(rest.headers, response.headers);
    });

    test('gives an AssertionFailure with the response', () async {
      final rest = (await fetch(MkAnswer.text(404, 'no'))).rest;
      final failures = [
        rest.assertStatus(200),
        rest.assertBody(equals('yes')),
        rest.assertHeader('x-kind', isNotEmpty),
        rest.assertBinary(isEmpty),
      ].map((result) => result.failureOrNull).toList();
      expect(failures, everyElement(isA<AssertionFailure>()));
      expect((failures.first! as AssertionFailure).response.status, 404);
      expect(failures.first!.message, contains('status'));
    });

    test('gives a DecodeFailure for a body that is not UTF-8', () async {
      final rest = (await fetch(MkAnswer(body: [0xff]))).rest;
      expect(rest.assertBody(anything).failureOrNull, isA<DecodeFailure>());
    });
  });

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

    test('gives an UnexpectedFailure if the handler throws', () {
      final error = StateError('boom');
      final response = RestResponse(DefaultResponse(status: 201));
      for (final result in [
        response.dispatch<int>(statuses: {201: (_) => throw error}),
        response.dispatch<int>(classes: {StatusClass.success: (_) => throw error}),
        response.dispatch<int>(otherwise: (_) => throw error),
      ]) {
        expect(result.failureOrNull, isA<UnexpectedFailure>().having((f) => f.cause, 'cause', same(error)));
        expect(result.failureOrNull?.retryable, isFalse);
      }
    });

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

    test('decodes the body and finds paths', () async {
      final json = (await fetch(
        MkAnswer.text(200, '{"user": {"emails": ["a@b.c"], "age": null}}'),
      )).json;
      expect(json.json().valueOrNull, {
        'user': {
          'emails': ['a@b.c'],
          'age': null,
        },
      });
      expect(json.assertJson('user.emails.0').valueOrNull, same(json));
      expect(json.assertJson('user.age').valueOrNull, same(json));
      expect(
        json.assertJson('user.emails.1').failureOrNull,
        isA<AssertionFailure>(),
      );
      expect(json.assertJson('name').failureOrNull, isA<AssertionFailure>());
    });

    test('gives a DecodeFailure for bad JSON', () async {
      final json = (await fetch(MkAnswer.text(200, '{oops'))).json;
      expect(json.json().failureOrNull, isA<DecodeFailure>());
      expect(json.assertJson('a').failureOrNull, isA<DecodeFailure>());
    });

    test('assertJson accepts only plain decimal list indexes', () {
      final reply = DefaultResponse.text(
        status: 200,
        body: '{"a":[10,20]}',
        headers: Headers.of({'Content-Type': 'application/json'}),
      );
      expect(reply.json.assertJson('a.0').isOk, isTrue);
      expect(reply.json.assertJson('a.1').isOk, isTrue);
      for (final bad in ['a.01', 'a.-0', 'a.+1', 'a. 1', 'a.1 ']) {
        expect(reply.json.assertJson(bad).failureOrNull, isA<AssertionFailure>(), reason: bad);
      }
    });

    test('json.decode gives a DecodeFailure if the decoder throws', () {
      final response = DefaultResponse.text(status: 200, body: '{"id":"x"}');
      final result = response.json.decode((json) => Ok((json! as Map)['id'] as int));
      expect(result.failureOrNull, isA<DecodeFailure>());
    });
  });

  group('XmlResponse', () {
    test('decodes the body and runs XPath queries', () async {
      final xml = (await fetch(
        MkAnswer.text(
          200,
          '<page><links><link rel="home" href="/h"/></links>'
          '<title>Hi</title></page>',
        ),
      )).xml;
      expect(xml.xml().valueOrNull?.rootElement.name.local, 'page');
      expect(xml.xpath('/page/title/text()').valueOrNull, ['Hi']);
      expect(xml.xpath("//link[@rel='home']/@href").valueOrNull, ['/h']);
      expect(xml.assertXPath('/page/links/link').valueOrNull, same(xml));
      expect(
        xml.assertXPath('/page/absent').failureOrNull,
        isA<AssertionFailure>(),
      );
    });

    test('gives failures for bad XML and bad XPath', () async {
      final bad = (await fetch(MkAnswer.text(200, '<a><b></a>'))).xml;
      expect(bad.xml().failureOrNull, isA<DecodeFailure>());
      expect(bad.xpath('/a').failureOrNull, isA<DecodeFailure>());
      expect(bad.assertXPath('/a').failureOrNull, isA<DecodeFailure>());
      final good = XmlResponse(
        DefaultResponse(status: 200, bytes: [60, 97, 47, 62]),
      );
      expect(good.xpath('///[').failureOrNull, isA<InvalidRequestFailure>());
    });

    Response reply(List<int> bytes, {String type = 'application/xml'}) =>
        DefaultResponse(status: 200, headers: Headers.of({'Content-Type': type}), bytes: bytes);

    test('uses the encoding of the XML declaration if the header has no charset', () {
      final bytes = latin1.encode('<?xml version="1.0" encoding="ISO-8859-1"?><a>café</a>');
      expect(reply(bytes).xml.xpath('/a').valueOrNull, ['café']);
    });

    test('accepts single quotes and a byte order mark', () {
      final bytes = [0xef, 0xbb, 0xbf, ...utf8.encode("<?xml version='1.0' encoding='UTF-8'?><a>é</a>")];
      expect(reply(bytes).xml.xpath('/a').valueOrNull, ['é']);
    });

    test('the charset of the header wins over the declaration', () {
      final bytes = utf8.encode('<?xml version="1.0" encoding="ISO-8859-1"?><a>café</a>');
      expect(reply(bytes, type: 'application/xml; charset=utf-8').xml.xpath('/a').valueOrNull, ['café']);
    });

    test('with no declaration and no charset, the body is UTF-8', () {
      expect(reply(utf8.encode('<a>café</a>')).xml.xpath('/a').valueOrNull, ['café']);
      expect(reply(latin1.encode('<a>café</a>')).xml.xml().failureOrNull, isA<DecodeFailure>());
    });
  });

  group('WebLink', () {
    test('keeps a copy of the params that cannot change', () {
      final params = {'rel': 'next'};
      final link = WebLink(uri: Uri.parse('/a'), params: params);
      params['rel'] = 'prev';
      expect(link.rel, 'next');
      expect(() => link.params['rel'] = 'last', throwsUnsupportedError);
      expect(link.resolve(Uri.parse('https://x.test/')).rel, 'next');
    });
  });

  group('WebLinkingResponse', () {
    Map<String, WebLink> links(String header) =>
        DefaultResponse(status: 200, headers: Headers.of({'Link': header})).webLinking.links;

    test('keeps each link of one relation type', () {
      final response = DefaultResponse(
        status: 200,
        headers: Headers.of({
          'Link': [
            '</en>; rel="alternate"; hreflang="en", </next>; rel="next"',
            '</de>; rel="Alternate Other"; hreflang="de", </later>; rel="next"',
          ],
        }),
      ).webLinking;
      expect(response.all.map((link) => '${link.uri}'), ['/en', '/next', '/de', '/later']);
      expect(response.rel('ALTERNATE').map((link) => link.params['hreflang']), ['en', 'de']);
      expect(response.rel('other').single.uri.path, '/de');
      expect(response.rel('none'), isEmpty);
      expect(response.links['alternate']?.uri.path, '/en');
      expect(response.links['next']?.uri.path, '/next');
    });

    test('reads the links of the Link headers', () async {
      final response = await fetch(
        MkAnswer().copyWith(
          headers: const Headers.empty()
              .add('Link', '</hey/foo>; title="Hi!"; rel=foo, </b>; rel="next"')
              .add('Link', '<http://localhost/o>; rel="other"')
              .add('Link', '</norel>; title="x"')
              .add('Link', 'broken'),
        ),
      );
      final links = response.webLinking.links;
      expect(links.keys, unorderedEquals(['foo', 'next', 'other']));
      expect(links['foo']?.uri, Uri.parse('/hey/foo'));
      expect(links['foo']?.params['title'], 'Hi!');
      expect(links['next']?.rel, 'next');
      expect(links['other']?.uri.host, 'localhost');
    });

    test('has no links without a Link header', () {
      final response = DefaultResponse(status: 200);
      expect(response.webLinking.links, isEmpty);
    });

    Map<String, WebLink> linksOf(String header) =>
        DefaultResponse(status: 200, headers: Headers.of({'Link': header})).webLinking.links;

    test('a tab is white space around a parameter', () {
      final found = linksOf('<https://a.test/1>;\trel=\t"next",\t<https://a.test/2>;\ttitle\t=\t"x";\trel=prev');
      expect(found.keys, unorderedEquals(['next', 'prev']));
      expect(found['prev']?.params['title'], 'x');
    });

    test('a quoted value with no end removes only its link', () {
      final found = linksOf('<https://a.test/1>; rel=next; title="oops, <https://a.test/2>; rel=prev');
      expect(found.keys, ['prev']);
      expect(found['prev']?.uri, Uri.parse('https://a.test/2'));
    });

    test('a quoted value with no end in the last link keeps the earlier links', () {
      final found = linksOf('<https://a.test/1>; rel="next", <https://a.test/2>; rel="prev');
      expect(found.keys, ['next']);
    });

    test('a comma or a semicolon in a URI or a quoted value does not divide a link', () {
      final found = links('<https://x.test/?ids=1,2;3>; rel="next"; title="a, b; c", <https://x.test/last>; rel=last');
      expect(found['next']?.uri.toString(), 'https://x.test/?ids=1,2;3');
      expect(found['next']?.params['title'], 'a, b; c');
      expect(found['last']?.uri.toString(), 'https://x.test/last');
    });

    test('a link with more than one relation type is in the map for each type', () {
      final found = links('<https://x.test/p/9>; rel="last Prev"');
      expect(found.keys, unorderedEquals(['last', 'prev']));
    });

    test('ignores a part that is not a link', () {
      expect(links('nonsense, <https://x.test/a>; rel=a').keys, ['a']);
      expect(links(''), isEmpty);
    });

    test('WebLink.resolve gives the full URI', () {
      final response = DefaultResponse(status: 200, headers: Headers.of({'Link': '</v1/users?page=2>; rel="next"'}));
      final next = response.webLinking.links['next']!.resolve(Uri.parse('https://api.test/v1/users'));
      expect(next.uri.toString(), 'https://api.test/v1/users?page=2');
      expect(next.rel, 'next');
    });
  });
}
