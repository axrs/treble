import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// The data that creates a user.
final class CreateUser {
  /// Creates the data from [name] and [email].
  const CreateUser({required this.name, required this.email});

  /// The name of the user.
  final String name;

  /// The email address of the user.
  final String email;

  /// The JSON object for this data.
  Map<String, Object?> toJson() => {'name': name, 'email': email};
}

/// A user that the server created.
final class User {
  /// Creates a user from [id], [name], and [email].
  const User({required this.id, required this.name, required this.email});

  /// The identifier that the server gave to the user.
  final int id;

  /// The name of the user.
  final String name;

  /// The email address of the user.
  final String email;

  /// Decodes a user from the decoded JSON value [json].
  ///
  /// Returns a [DecodeFailure] if [json] is not an object with the correct
  /// keys and types.
  static Result<User> fromJson(Object? json) => switch (json) {
    {
      'id': final int id,
      'name': final String name,
      'email': final String email,
    } =>
      Ok(User(id: id, name: name, email: email)),
    _ => const Err(DecodeFailure('The JSON body is not a user.')),
  };

  @override
  String toString() => 'User(id: $id, name: $name, email: $email)';
}

/// Posts [user] to the `users` path of [api] and decodes the reply.
///
/// Returns a [StatusFailure] if the status is not 201, and a
/// [DecodeFailure] if the body is not a user.
Future<Result<User>> createUser(Api api, CreateUser user) => api
    .post('users', body: JsonBody(user.toJson()))
    .andThen((r) => r.rest.assertStatus(201))
    .andThen((r) => r.json.decode(User.fromJson));

/// Creates users on a local mock server.
///
/// The server gives a user, then a refusal, then a body that is not a user.
Future<void> main() async {
  final container = MkServerContainer()
    ..next(
      MkAnswer.text(
        201,
        '{"id": 7, "name": "Jeff", "email": "jeff@example.com"}',
      ).copyWith(reason: 'Created'),
    )
    ..next(MkAnswer.text(422, '{"error": "The email is in use."}'))
    ..next(MkAnswer.text(201, '{"id": "seven"}'));
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  final api = Api(
    base: home,
    wire: const HttpWire(),
    headers: Headers.of({'Accept': 'application/json'}),
  );
  const jeff = CreateUser(name: 'Jeff', email: 'jeff@example.com');
  for (var i = 0; i < 3; i++) {
    switch (await createUser(api, jeff)) {
      case Ok(value: final user):
        print('Created: $user');
      case Err(failure: StatusFailure(:final status, :final response)):
        print('Refused: $status Body: ${response.text.valueOrNull}');
      case Err(:final failure):
        print('Failed: $failure');
    }
  }

  final query = container.take().valueOrNull;
  print('The server received: ${query?.text.valueOrNull}');
  await container.stop();
}
