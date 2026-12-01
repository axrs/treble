import 'package:matcher/matcher.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble_http/treble_http.dart';

/// Matches an [MkAnswer] that has the status [status].
Matcher answerHasStatus(int status) =>
    isA<MkAnswer>().having((answer) => answer.status, 'status', status);

/// Uses a mock server that gives different answers to different requests,
/// then examines the requests that the server received.
Future<void> main() async {
  final container = MkServerContainer()
    // The container gives the first answer that agrees with the request.
    // Thus this answer refuses each request that has no credentials.
    ..next(
      MkAnswer(
        status: 401,
        reason: 'Unauthorized',
        headers: Headers.of({'WWW-Authenticate': 'Basic realm="users"'}),
      ),
      condition: hasHeader('Authorization', isEmpty),
      count: 10,
    )
    // This answer is only for a POST to /users with a JSON body.
    ..next(
      MkAnswer.text(201, '{"id": 7}').copyWith(
        reason: 'Created',
        headers: Headers.of({
          'Content-Type': 'application/json',
          'Location': '/users/7',
        }),
      ),
      condition: allOf(
        hasMethod(HttpMethod.post),
        hasPath('/users'),
        hasHeader('Content-Type', contains(startsWith('application/json'))),
        hasBody(contains('"name":"Jeff"')),
      ),
    )
    // The container can give this answer two times.
    ..next(
      MkAnswer.text(200, '{"id": 7, "name": "Jeff", "roles": ["admin"]}'),
      condition: allOf(
        hasMethod('GET'),
        hasPath(matches(r'^/users/\d+$')),
        hasQuery('expand', ['roles']),
      ),
      count: 2,
    )
    // This answer has no condition. It is for each other request.
    ..next(MkAnswer(status: 404, reason: 'Not Found'), count: 10);
  final home = (await container.start()).valueOrNull;
  if (home == null) return;

  // BasicAuthWire reads the credentials from the user information.
  final users = Request(
    uri: home.withUserInfo('jeff:secret').appendPath('users'),
    wire: const HttpWire(),
  ).through(BasicAuthWire.new);

  final refused = await Request(uri: home.appendPath('users'), wire: const HttpWire()).fetch();
  print('No credentials: ${refused.valueOrNull?.status}');

  final created = await users
      .copyWith(method: HttpMethod.post, body: JsonBody({'name': 'Jeff'}))
      .fetch();
  final location = created.valueOrNull?.headers.first('Location') ?? '';
  print('Created: ${created.valueOrNull?.status} at $location');

  final user = users.copyWith(
    uri: users.uri.resolve(location).queryParam('expand', 'roles'),
  );
  for (var i = 0; i < 2; i++) {
    final read = await user.fetch();
    final name = read.valueOrNull?.json.assertJson('name').valueOrNull;
    print(
      'Read ${i + 1}: ${read.valueOrNull?.status}, name found: '
      '${name != null}',
    );
  }

  // The answer for a read is used. The container gives the last answer.
  final missing = await user.fetch();
  print('Read 3: ${missing.valueOrNull?.status}');

  print('Queries: ${container.queries}');

  // Take the query that got a specified answer.
  final post = container.take(answer: answerHasStatus(201)).valueOrNull;
  print('The POST had the body: ${post?.text.valueOrNull}');
  print(
    'The POST had credentials: '
    '${hasHeader('Authorization', [startsWith('Basic ')]).matches(post, {})}',
  );

  // Take all queries that got the same answer.
  final reads = container
      .takeAll(answer: answerHasBody(contains('"roles"')))
      .valueOrNull;
  print('Reads with roles: ${reads?.length}');

  // Without a matcher, take() returns the oldest query that remains.
  final oldest = container.take().valueOrNull;
  print('Oldest query that remains: $oldest');
  print('Queries that remain: ${container.queries}');

  // An empty container gives a failure, not an exception.
  container.take();
  print('Empty: ${container.take().failureOrNull?.message}');

  await container.stop();
}
