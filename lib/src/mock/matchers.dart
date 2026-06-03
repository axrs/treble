import 'dart:convert';

import 'package:matcher/matcher.dart';

import '../core/http_method.dart';
import 'mk_answer.dart';
import 'mk_container.dart';
import 'mk_query.dart';

/// Matches an [MkQuery] that has the HTTP method [method].
///
/// The [method] can be an [HttpMethod], a [String], or a [Matcher].
Matcher hasMethod(Object method) =>
    isA<MkQuery>().having((query) => query.method.value, 'method', method);

/// Matches an [MkQuery] that has the HTTP method [method] and the path
/// [path].
///
/// The [method] can be an [HttpMethod] or a [String]. The [path] can be a
/// [String] or a [Matcher].
///
/// ```dart
/// mock.next(MkAnswer.json(201, {'id': 7}), condition: hasRoute(HttpMethod.post, '/users'));
/// ```
Matcher hasRoute(Object method, Object path) => allOf(hasMethod(method), hasPath(path));

/// Matches an [MkQuery] whose URI path matches [matcher].
Matcher hasPath(Object matcher) =>
    isA<MkQuery>().having((query) => query.uri.path, 'path', matcher);

/// Matches an [MkQuery] whose query parameter [name] has values that match
/// [matcher].
///
/// The matched value is the list of the values of the parameter.
Matcher hasQuery(String name, Object matcher) => isA<MkQuery>().having(
  (query) => query.uri.queryParametersAll[name] ?? const <String>[],
  'query parameter "$name"',
  matcher,
);

/// Matches an [MkQuery] whose header [name] has values that match [matcher].
///
/// The matched value is the list of the values of the header.
Matcher hasHeader(String name, Object matcher) => isA<MkQuery>().having(
  (query) => query.headers.values(name),
  'header "$name"',
  matcher,
);

/// Matches an [MkQuery] whose body text matches [matcher].
Matcher hasBody(Object matcher) =>
    isA<MkQuery>().having((query) => query.text.valueOrNull, 'body', matcher);

/// Matches an [MkQuery] whose body, decoded as JSON, matches [matcher].
///
/// A body that is not valid JSON does not match.
Matcher hasJson(Object? matcher) => _HasJson(wrapMatcher(matcher));

final class _HasJson extends Matcher {
  const _HasJson(this._matcher);

  final Matcher _matcher;

  static (bool, Object?) _decode(Object? item) {
    if (item is! MkQuery) return (false, null);
    try {
      return (true, jsonDecode(item.text.valueOrNull ?? ''));
    } on FormatException {
      return (false, null);
    }
  }

  @override
  bool matches(Object? item, Map<Object?, Object?> matchState) {
    final (valid, json) = _decode(item);
    return valid && _matcher.matches(json, matchState);
  }

  @override
  Description describe(Description description) =>
      description.add('an MkQuery with a JSON body that is ').addDescriptionOf(_matcher);

  @override
  Description describeMismatch(
    Object? item,
    Description mismatchDescription,
    Map<Object?, Object?> matchState,
    bool verbose,
  ) {
    final (valid, json) = _decode(item);
    if (!valid) return mismatchDescription.add('has a body that is not JSON');
    return mismatchDescription.add('has the JSON body ').addDescriptionOf(json);
  }
}

/// Matches an [MkQuery] whose body bytes match [matcher].
Matcher hasBodyBytes(Object matcher) =>
    isA<MkQuery>().having((query) => query.body, 'body bytes', matcher);

/// Matches an [MkAnswer] whose body text matches [matcher].
Matcher answerHasBody(Object matcher) => isA<MkAnswer>().having(
  (answer) => answer.text.valueOrNull,
  'body',
  matcher,
);

/// Matches an [MkAnswer] whose header [name] has values that match
/// [matcher].
///
/// The matched value is the list of the values of the header.
Matcher answerHasHeader(String name, Object matcher) => isA<MkAnswer>().having(
  (answer) => answer.headers.values(name),
  'header "$name"',
  matcher,
);

/// Matches an [MkAnswers] mock that gave each answer as many times as its
/// count.
///
/// Use it at the end of a test to find answers that the code does not
/// need. If the match fails, the message contains the report of
/// [MkAnswers.describe].
///
/// ```dart
/// expect(mock, allAnswersUsed);
/// ```
const Matcher allAnswersUsed = _AllAnswersUsed();

final class _AllAnswersUsed extends Matcher {
  const _AllAnswersUsed();

  @override
  bool matches(Object? item, Map<Object?, Object?> matchState) => item is MkAnswers && item.unused == 0;

  @override
  Description describe(Description description) => description.add('a mock that gave each answer');

  @override
  Description describeMismatch(
    Object? item,
    Description mismatchDescription,
    Map<Object?, Object?> matchState,
    bool verbose,
  ) {
    if (item is! MkAnswers) return mismatchDescription.add('is not an MkAnswers mock');
    return mismatchDescription.add('did not give ${item.unused} answers:\n${item.describe()}');
  }
}
