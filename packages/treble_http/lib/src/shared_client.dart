import 'abortable_client.dart';

/// An owner of one [AbortableClient] that many requests share.
///
/// The owner creates the client on first use. Call [close] after all
/// requests are complete.
final class SharedClient {
  /// Creates an owner that makes its client with [create].
  ///
  /// If [create] is `null`, the owner uses [AbortableClient.new].
  SharedClient({AbortableClient Function()? create}) : _create = create ?? AbortableClient.new;

  final AbortableClient Function() _create;
  AbortableClient? _client;

  /// The shared client.
  AbortableClient get client => _client ??= _create();

  /// Closes the shared client and releases its connections.
  ///
  /// The next read of [client] creates a new client.
  Future<void> close() async {
    _client?.close();
    _client = null;
  }
}
