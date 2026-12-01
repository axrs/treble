import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// A user that the server created.
final class User {
  /// Creates a user from [id] and [name].
  const User({required this.id, required this.name});

  /// The identifier that the server gave to the user.
  final int id;

  /// The name of the user.
  final String name;

  /// Decodes a user from the decoded JSON value [json].
  static Result<User> fromJson(Object? json) => switch (json) {
    {'id': final int id, 'name': final String name} => Ok(User(id: id, name: name)),
    _ => const Err(DecodeFailure('The JSON body is not a user.')),
  };

  @override
  String toString() => 'User($id, $name)';
}

/// The outcome of a request to create a user.
///
/// A 409 and a 422 are normal business results, not failures.
sealed class CreateOutcome {}

/// The server created the [user].
final class Created extends CreateOutcome {
  /// Creates the outcome for [user].
  Created(this.user);

  /// The new user.
  final User user;

  @override
  String toString() => 'Created($user)';
}

/// The user exists already.
final class Conflict extends CreateOutcome {
  /// Creates the outcome with the [message] of the server.
  Conflict(this.message);

  /// The text that the server gave.
  final String message;

  @override
  String toString() => 'Conflict($message)';
}

/// The server refused one or more fields.
final class Invalid extends CreateOutcome {
  /// Creates the outcome with the refused [fields].
  Invalid(this.fields);

  /// The refused fields and the reason for each field.
  final Map<String, Object?> fields;

  /// Decodes the outcome from the decoded JSON value [json].
  static Result<CreateOutcome> fromJson(Object? json) => switch (json) {
    {'fields': final Map<String, Object?> fields} => Ok(Invalid(fields)),
    _ => const Err(DecodeFailure('The JSON body has no fields.')),
  };

  @override
  String toString() => 'Invalid($fields)';
}

/// A failure because the server refused one or more fields.
///
/// This user failure shows the failure pathway for a 422.
final class ValidationFailure extends HttpFailure {
  /// Creates a failure with the refused [fields].
  const ValidationFailure(this.fields) : super('The server refused the data.');

  /// The refused fields and the reason for each field.
  final Map<String, Object?> fields;
}

/// Style A: a `switch` on the response selects a pathway for each status.
Result<CreateOutcome> outcomeBySwitch(Response r) => switch (r) {
  Response(status: 201) => r.json.decode(User.fromJson).map(Created.new),
  Response(status: 409) => Ok(Conflict(r.text.valueOr(''))),
  Response(status: 422) => r.json.decode(Invalid.fromJson),
  _ => Err(StatusFailure(response: r, expected: '<201> or <409> or <422>')),
};

/// Style B: `dispatch` selects a handler from a map of statuses.
///
/// If no handler matches, `dispatch` returns a [StatusFailure].
Result<CreateOutcome> outcomeByDispatch(Response r) => r.rest.dispatch<CreateOutcome>(
  statuses: {
    201: (r) => r.json.decode(User.fromJson).map(Created.new),
    409: (r) => Ok(Conflict(r.text.valueOr(''))),
    422: (r) => r.json.decode(Invalid.fromJson),
  },
);

/// The failure pathway: only a 201 is a success.
///
/// A 409 changes into the user that exists, with `recover`. A 422 changes into a
/// [ValidationFailure]. Other statuses stay a [StatusFailure].
Future<Result<User>> createOrFind(Request request) => request
    .fetch()
    .andThen((r) => r.rest.assertStatus(201))
    .andThen((r) => r.json.decode(User.fromJson))
    .recover(
      (failure) => switch (failure) {
        StatusFailure(status: 409) => const Ok(User(id: 1, name: 'existing')),
        StatusFailure(status: 422, :final response) => response.json.decode(
          (json) => Err(ValidationFailure(json is Map<String, Object?> ? json : const {})),
        ),
        _ => Err(failure),
      },
    );

/// Sends four requests to a mock server with each style.
Future<void> main() async {
  final container = MkServerContainer();
  final home = (await container.start()).valueOrNull;
  if (home == null) return;
  final request = Request(uri: home.appendPath('users'), method: HttpMethod.post, wire: const HttpWire());

  void queue() => container
    ..next(MkAnswer.text(201, '{"id": 7, "name": "Jeff"}'))
    ..next(MkAnswer.text(409, 'The user exists.'))
    ..next(MkAnswer.text(422, '{"fields": {"email": "is not valid"}}'))
    ..next(MkAnswer.text(503, 'Try later.'));

  for (final (name, toOutcome) in [('switch', outcomeBySwitch), ('dispatch', outcomeByDispatch)]) {
    queue();
    for (var i = 0; i < 4; i++) {
      final result = await request.fetch().andThen(toOutcome);
      switch (result) {
        case Ok(value: Created(:final user)):
          print('$name: created $user');
        case Ok(value: Conflict(:final message)):
          print('$name: conflict: $message');
        case Ok(value: Invalid(:final fields)):
          print('$name: invalid: $fields');
        case Err(failure: StatusFailure(:final status, :final expected)):
          print('$name: unexpected status $status, expected $expected');
        case Err(:final failure):
          print('$name: failed: $failure');
      }
    }
  }

  queue();
  for (var i = 0; i < 4; i++) {
    switch (await createOrFind(request)) {
      case Ok(value: final user):
        print('recover: user $user');
      case Err(failure: ValidationFailure(:final fields)):
        print('recover: validation: $fields');
      case Err(:final failure):
        print('recover: failed: $failure');
    }
  }
  await container.stop();
}
