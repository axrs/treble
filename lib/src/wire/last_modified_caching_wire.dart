import '../core/wire.dart';
import 'header_based_caching_wire.dart';
import 'response_store.dart';

/// A wire that keeps responses by their `Last-Modified` header.
///
/// The wire sends the kept date in the `If-Modified-Since` header. If the
/// server replies with status 304, the wire returns the kept response.
final class LastModifiedCachingWire extends HeaderBasedCachingWire {
  /// Creates a wire that sends through `origin`.
  ///
  /// If `store` is `null`, the wire creates its own store.
  LastModifiedCachingWire(super.origin, {super.store})
    : super(
        versionHeader: 'Last-Modified',
        conditionHeader: 'If-Modified-Since',
      );

  @override
  String get name => 'LastModifiedCachingWire';

  /// Returns a [WireDecorator] that makes a [LastModifiedCachingWire] with these options.
  ///
  /// If [store] is `null`, this method creates one [MemoryResponseStore].
  /// All wires that the decorator makes use that store. Thus the requests
  /// that use the decorator share the kept responses.
  static WireDecorator decorator({ResponseStore? store}) {
    final shared = store ?? MemoryResponseStore();
    return (origin) => LastModifiedCachingWire(origin, store: shared);
  }
}
