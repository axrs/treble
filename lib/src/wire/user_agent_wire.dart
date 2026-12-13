import '../core/request.dart';
import '../core/response.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import '../core/trace.dart';
import '../core/wire.dart';

/// A [Wire] that adds a `User-Agent` header to each request.
///
/// The wire does not change a request that already has the header.
final class UserAgentWire implements NamedWire, StreamWire {
  /// Creates a wire that sends [agent] through [origin].
  const UserAgentWire(this.origin, {this.agent = 'Treble'});

  /// Returns a [WireDecorator] that makes a [UserAgentWire] with these
  /// options.
  ///
  /// ```dart
  /// request.through(UserAgentWire.decorator(agent: 'MyApp/1.0'));
  /// ```
  static WireDecorator decorator({String agent = 'Treble'}) =>
      (origin) => UserAgentWire(origin, agent: agent);

  /// The wire that receives the changed request.
  final Wire origin;

  /// The value of the `User-Agent` header.
  final String agent;

  @override
  String get name => 'UserAgentWire';

  @override
  Future<Result<Response>> send(Request request) => origin.send(_prepare(request));

  @override
  Future<Result<StreamedResponse>> stream(Request request) => origin.streamOrSend(_prepare(request));

  Request _prepare(Request request) => request.headers.contains('User-Agent')
      ? request
      : request.copyWith(headers: request.headers.add('User-Agent', agent));
}
