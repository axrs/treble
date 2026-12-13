import '../core/wire.dart';
import 'header_based_caching_wire.dart';
import 'response_store.dart';

/// A wire that keeps responses by their `ETag` header.
///
/// The wire sends the kept tag in the `If-None-Match` header. If the server
/// replies with status 304, the wire returns the kept response.
final class ETagCachingWire extends HeaderBasedCachingWire {
  /// Creates a wire that sends through `origin`.
  ///
  /// If `store` is `null`, the wire creates its own store.
  ETagCachingWire(super.origin, {super.store}) : super(versionHeader: 'ETag', conditionHeader: 'If-None-Match');

  @override
  String get name => 'ETagCachingWire';

  /// Returns a [WireDecorator] that makes an [ETagCachingWire] with these options.
  ///
  /// If [store] is `null`, this method creates one [MemoryResponseStore].
  /// All wires that the decorator makes use that store. Thus the requests
  /// that use the decorator share the kept responses.
  static WireDecorator decorator({ResponseStore? store}) {
    final shared = store ?? MemoryResponseStore();
    return (origin) => ETagCachingWire(origin, store: shared);
  }
}
