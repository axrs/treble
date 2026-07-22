import 'abortable_client.dart';

/// Returns a client for one request of `HttpWire`.
///
/// In a browser, the browser controls the connect time. Thus this function
/// does not use [connect].
AbortableClient ownClient(Duration? connect) => AbortableClient();
