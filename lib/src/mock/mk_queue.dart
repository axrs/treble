import 'dart:convert';

import 'package:matcher/matcher.dart';

import '../core/headers.dart';
import '../core/http_failure.dart';
import '../core/result.dart';
import 'mk_answer.dart';
import 'mk_container.dart';
import 'mk_query.dart';

/// The list of answers and the record of queries that each mock shares.
///
/// The public libraries do not export this mixin.
mixin MkQueue implements MkAnswers {
  final List<_Conditional> _answers = [];
  final List<_Served> _served = [];
  final List<_Event> _history = [];

  /// The name of the mock in the report of [describe].
  String get scenarioName => '$runtimeType';

  @override
  void Function(String message)? verboseLog;

  /// The maximum number of characters of a body in the verbose log.
  static const int _maxLoggedBody = 500;

  /// Writes [message] to the [verboseLog], if there is one.
  ///
  /// The mock calls [message] only if there is a log. Thus the log costs
  /// nothing when it is off.
  void verbose(String Function() message) {
    final log = verboseLog;
    if (log == null) return;
    for (final line in message().split('\n')) {
      log('[$scenarioName] $line');
    }
  }

  @override
  void next(MkAnswer answer, {Matcher? condition, int count = 1}) {
    final item = _Conditional(answer, condition ?? anything, count < 0 ? 0 : count);
    _answers.add(item);
    verbose(
      () =>
          'added answer #${_answers.length}: $answer, count ${item.count}${count < 0 ? ' (from $count)' : ''}\n'
          '  when: ${_condition(item.condition)}',
    );
  }

  @override
  Result<MkQuery> take({Matcher? answer}) {
    final matcher = answer ?? anything;
    for (var i = 0; i < _served.length; i++) {
      if (matcher.matches(_served[i].answer, <Object?, Object?>{})) {
        final served = _served.removeAt(i);
        verbose(() => 'take: ${served.query} (it got ${served.answer}), ${_served.length} left');
        return Ok(served.query);
      }
    }
    verbose(() => 'take: no query got an answer that is ${_condition(matcher)}, ${_served.length} not taken');
    return const Err(InvalidRequestFailure('The mock has no such query.'));
  }

  @override
  Result<List<MkQuery>> takeAll({required Matcher answer}) {
    final found = _served.where((item) => answer.matches(item.answer, <Object?, Object?>{})).toList();
    if (found.isEmpty) {
      verbose(() => 'takeAll: no query got an answer that is ${_condition(answer)}');
      return const Err(InvalidRequestFailure('The mock has no such query.'));
    }
    _served.removeWhere(found.contains);
    verbose(() => 'takeAll: ${found.length} queries, ${_served.length} left');
    return Ok([for (final item in found) item.query]);
  }

  @override
  int get queries => _served.length;

  @override
  int get unused => _answers.fold(0, (sum, item) => sum + item.remaining);

  /// Returns the answer for [query] and records the query, or returns
  /// `null` if no answer agrees.
  ///
  /// If a condition throws an error, this method returns an answer with
  /// status 500 that describes the error. It does not record the query.
  MkAnswer? answer(MkQuery query) {
    final number = _history.length + 1;
    verbose(() => 'query #$number: ${_queryText(query)}');
    for (final (index, item) in _answers.indexed) {
      final label = 'answer #${index + 1}';
      if (item.remaining <= 0) {
        verbose(() => '  $label skipped: ${item.count == 0 ? 'count is 0' : 'used ${item.used}/${item.count}'}');
        continue;
      }
      final state = <Object?, Object?>{};
      final bool agrees;
      try {
        agrees = item.condition.matches(query, state);
      } on Object catch (error) {
        verbose(() => '  $label condition failed: $error\n  reply: 500');
        _history.add(_Event(query, null, 'CONDITION FAILED: $error'));
        return MkAnswer(
          status: 500,
          reason: 'Internal Server Error',
          body: utf8.encode('The condition of an answer failed: $error'),
        );
      }
      if (!agrees) {
        verbose(() => '  $label does not match: ${_mismatch(item.condition, query, state)}');
        continue;
      }
      item.remaining--;
      _served.add(_Served(query, item.answer));
      _history.add(_Event(query, item, null));
      verbose(() => '  $label matches: ${item.answer}, used ${item.used}/${item.count}');
      return item.answer;
    }
    verbose(() => '  no answer matches. reply: 500');
    _history.add(_Event(query, null, 'NO MATCH'));
    return null;
  }

  static String _queryText(MkQuery query) {
    final lines = ['${query.method.value} ${query.uri}'];
    for (final MapEntry(:key, :value) in query.headers.entries) {
      lines.add('  $key: $value');
    }
    if (query.body.isNotEmpty) {
      final text = query.text.valueOrNull ?? '<${query.body.length} bytes>';
      lines.add(
        text.length <= _maxLoggedBody
            ? '  body: $text'
            : '  body: ${text.substring(0, _maxLoggedBody)}... <${text.length - _maxLoggedBody} more characters>',
      );
    }
    return lines.join('\n');
  }

  static String _mismatch(Matcher matcher, MkQuery query, Map<Object?, Object?> state) {
    try {
      final text = matcher.describeMismatch(query, StringDescription(), state, false).toString().trim();
      if (text.isEmpty) return 'it is not ${_condition(matcher)}';
      // Indent the detail lines, for example the text diff, under the step.
      return text.split('\n').where((line) => line.trim().isNotEmpty).join('\n      ');
    } on Object catch (error) {
      return '<the mismatch cannot be described: $error>';
    }
  }

  @override
  String describe() {
    final unusedAnswers = _answers.where((item) => item.remaining > 0).length;
    final missed = _history.where((event) => event.answer == null).length;
    final lines = <String>[
      '$scenarioName scenario: ${_count(_answers.length, 'answer')} ($unusedAnswers not used), '
          '${_count(_history.length, 'query', 'queries')} ($missed with no match)',
      'Answers:',
      if (_answers.isEmpty) '  (none)',
      for (final (index, item) in _answers.indexed) ...[
        '  #${index + 1} [${item.state} ${item.used}/${item.count}] ${item.answer}',
        '     when: ${_condition(item.condition)}',
      ],
      'Queries:',
      if (_history.isEmpty) '  (none)',
      for (final (index, event) in _history.indexed)
        '  ${index + 1}. ${event.query.method.value} ${event.query.uri} -> '
            '${switch (event.answer) {
              final item? => '#${_answers.indexOf(item) + 1} (${item.answer.status})',
              null => '${event.problem} (500)',
            }}',
    ];
    return lines.join('\n');
  }

  @override
  void debugPrint({void Function(String message) log = print}) => log(describe());

  @override
  Result<void> verifyAllUsed() {
    final left = unused;
    if (left == 0) return const Ok(null);
    return Err(UnusedAnswersFailure(unused: left, report: describe()));
  }

  static String _count(int count, String one, [String? many]) => '$count ${count == 1 ? one : many ?? '${one}s'}';

  static String _condition(Matcher matcher) {
    try {
      // The request matchers describe the type each time. Remove it.
      return matcher.describe(StringDescription()).toString().replaceAll("<Instance of 'MkQuery'> with ", '');
    } on Object catch (error) {
      return '<the condition cannot be described: $error>';
    }
  }
}

/// Returns [headers] with one value for each name, as a transport sends
/// them.
///
/// A transport sends the values of one name on one line, divided by `, `,
/// or by `; ` for `Cookie`. The names are in lower case.
Headers joinedHeaders(Headers headers) {
  var joined = const Headers.empty();
  for (final MapEntry(:key, :value) in headers.toMap().entries) {
    joined = joined.add(key, value.join(key == 'cookie' ? '; ' : ', '));
  }
  return joined;
}

final class _Conditional {
  _Conditional(this.answer, this.condition, this.count) : remaining = count;

  final MkAnswer answer;
  final Matcher condition;
  final int count;
  int remaining;

  int get used => count - remaining;

  String get state => switch (this) {
    _ when count == 0 => 'NEVER',
    _ when remaining == 0 => 'USED',
    _ when used == 0 => 'NOT USED',
    _ => 'PARTLY USED',
  };
}

/// One query that the mock received, with the answer that it got.
final class _Event {
  const _Event(this.query, this.answer, this.problem);

  final MkQuery query;

  /// The answer, or `null` if the query got no answer.
  final _Conditional? answer;

  /// The reason for no answer, or `null`.
  final String? problem;
}

final class _Served {
  const _Served(this.query, this.answer);

  final MkQuery query;
  final MkAnswer answer;
}

/// Returns the response headers of [headers], as a client receives them.
///
/// A client joins the values of one name with `, `. It keeps each
/// `Set-Cookie` value apart, because a cookie can contain a comma. It also
/// keeps each `Location` value apart, because a joined value is a URI that
/// no header gave. The names are in lower case.
Headers receivedHeaders(Headers headers) {
  var joined = const Headers.empty();
  for (final MapEntry(:key, :value) in headers.toMap().entries) {
    if (key == 'set-cookie' || key == 'location') {
      for (final item in value) {
        joined = joined.add(key, item);
      }
    } else {
      joined = joined.add(key, value.join(', '));
    }
  }
  return joined;
}

/// Returns why a server cannot send [answer], or `null` if it can.
///
/// The status must have three digits. A header name must be a token, and a
/// header value must have only visible ASCII characters, spaces, and tabs.
String? answerProblem(MkAnswer answer) {
  if (answer.status < 100 || answer.status > 999) {
    return 'the status ${answer.status} does not have three digits';
  }
  if (answer.reason.codeUnits.any((code) => code != 0x09 && (code < 0x20 || code > 0x7e))) {
    return 'the reason ${jsonEncode(answer.reason)} has a character that is not visible ASCII';
  }
  for (final MapEntry(:key, :value) in answer.headers.entries) {
    if (!_token.hasMatch(key)) return 'the header name ${jsonEncode(key)} is not a token';
    if (value.codeUnits.any((code) => code != 0x09 && (code < 0x20 || code > 0x7e))) {
      return 'the value of the header ${jsonEncode(key)} has a character that is not visible ASCII';
    }
  }
  return null;
}

final RegExp _token = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// The body of the reply with status 500 for an answer that a server
/// cannot send.
String answerProblemText(String problem) => 'The answer is not valid: $problem.';
