import 'package:matcher/matcher.dart';

import '../core/http_failure.dart';
import '../core/result.dart';
import 'mk_answer.dart';
import 'mk_query.dart';

/// A mock that gives prepared answers to requests and records the requests.
///
/// Add answers with [next]. Send requests. Then read the received requests
/// with [take].
///
/// The mock is mutable. It keeps the answers and the queries.
abstract interface class MkAnswers {
  /// Adds [answer] to the list of answers.
  ///
  /// The mock gives the first answer in the list that agrees with the
  /// request. An answer agrees if the [MkQuery] matches [condition] and the
  /// mock gave the answer fewer than [count] times. If no answer agrees,
  /// the mock replies with status 500. A [count] of `0` or less adds an
  /// answer that the mock never gives.
  void next(MkAnswer answer, {Matcher? condition, int count = 1});

  /// Removes and returns the oldest query.
  ///
  /// If [answer] is not `null`, this method uses the oldest query that got
  /// an [MkAnswer] that matches [answer]. Returns an
  /// [InvalidRequestFailure] if there is no such query.
  Result<MkQuery> take({Matcher? answer});

  /// Removes and returns all queries that got an answer that matches
  /// [answer].
  ///
  /// Returns an [InvalidRequestFailure] if there is no such query.
  Result<List<MkQuery>> takeAll({required Matcher answer});

  /// The number of queries that [take] and [takeAll] did not remove.
  int get queries;

  /// The number of times that the mock can still give an answer.
  ///
  /// Use it to check that the code sent all expected requests:
  /// `expect(mock.unused, 0)`.
  int get unused;

  /// The function that receives the verbose log, or `null` for no log.
  ///
  /// Set it to see each step of the mock while a test runs. The log shows:
  ///
  /// - each answer that you add
  /// - each query that the mock receives
  /// - each answer that the mock examines
  /// - why a condition does not match
  /// - each call to [take] and [takeAll]
  ///
  /// In a Flutter test, give `debugPrint`.
  ///
  /// ```dart
  /// final mock = MkWire()..verboseLog = print;
  /// ```
  ///
  /// ```text
  /// [MkWire] query #1: GET https://api.test/v1/users
  /// [MkWire]   answer #1 does not match: has `method` with value 'GET' which is different.
  /// [MkWire]   answer #2 matches: MkAnswer(200 OK), used 1/1
  /// ```
  abstract void Function(String message)? verboseLog;

  /// Returns a text report of the scenario of the mock.
  ///
  /// The report shows each answer, in sequence, with its condition and its
  /// state: `USED`, `PARTLY USED`, `NOT USED`, or `NEVER` for a count of
  /// `0`. It also shows each query that the mock received, with the answer
  /// that it got, or `NO MATCH`. [take] and [takeAll] do not remove a query
  /// from the report.
  ///
  /// ```text
  /// MkWire scenario: 2 answers (1 not used), 2 queries (1 with no match)
  /// Answers:
  ///   #1 [USED 1/1] MkAnswer(201 Created)
  ///      when: (`method`: 'POST' and `path`: '/v1/users')
  ///   #2 [NOT USED 0/1] MkAnswer(404 Not Found)
  ///      when: anything
  /// Queries:
  ///   1. POST https://api.test/v1/users -> #1 (201)
  ///   2. GET https://api.test/v1/other -> NO MATCH (500)
  /// ```
  String describe();

  /// Writes the report of [describe] to [log].
  ///
  /// The default [log] is `print`. In a Flutter test, give `debugPrint`.
  void debugPrint({void Function(String message) log});

  /// Checks that the mock gave each answer as many times as its count.
  ///
  /// Use it to find an answer that the code under test does not need. Such
  /// an answer is a sign of a mock with too many answers. Returns an
  /// [UnusedAnswersFailure] that contains the report of [describe] if an
  /// answer is not fully used. An answer with a count of `0` does not cause
  /// a failure. In a test, the matcher `allAnswersUsed` gives a clear
  /// message: `expect(mock, allAnswersUsed)`.
  Result<void> verifyAllUsed();
}

/// A failure because a mock did not give each of its answers.
///
/// [MkAnswers.verifyAllUsed] gives this failure.
final class UnusedAnswersFailure extends HttpFailure {
  /// Creates a failure for [unused] answers with the [report] of the mock.
  const UnusedAnswersFailure({required this.unused, required this.report})
    : super('The mock did not give each answer.');

  /// The number of times that the mock can still give an answer.
  final int unused;

  /// The report of the scenario, from [MkAnswers.describe].
  final String report;

  @override
  String toString() => '${super.toString()}\n$report';
}

/// A mock HTTP server for tests.
///
/// Add answers with [next]. Start the server with [start]. Send requests to
/// [home]. Then read the received requests with [take]. Stop the server with
/// [stop].
abstract interface class MkContainer implements MkAnswers {
  /// Starts the server on [port] and returns its home address.
  ///
  /// The value `0` selects a free port. Returns a failure if the server
  /// cannot start.
  Future<Result<Uri>> start({int port = 0});

  /// Stops the server.
  Future<void> stop();

  /// The home address of the server.
  ///
  /// The address is valid only after [start] completes.
  Uri get home;
}
