/// The wires that change how Treble sends a request.
///
/// The `TrustedWire`, `PinnedWire`, and `FcWire` classes are in `io.dart`,
/// because they need `dart:io`.
library;

export 'src/wire/auto_redirecting_wire.dart';
export 'src/wire/basic_auth_wire.dart';
export 'src/wire/body_limit_wire.dart';
export 'src/wire/caching_wire.dart';
export 'src/wire/cookie_optimizing_wire.dart';
export 'src/wire/etag_caching_wire.dart';
export 'src/wire/etag_checking_wire.dart';
export 'src/wire/gzip_request_wire.dart';
export 'src/wire/header_based_caching_wire.dart';
export 'src/wire/https_only_wire.dart' hide runHttpsOnly;
export 'src/wire/last_modified_caching_wire.dart';
export 'src/wire/log_policy.dart' hide modeOf, nextLogId, traceText;
export 'src/wire/log_wire.dart';
export 'src/wire/one_minute_wire.dart';
export 'src/wire/response_store.dart' show MemoryResponseStore, ResponseStore;
export 'src/wire/retry_wire.dart';
export 'src/wire/token_auth_wire.dart';
export 'src/wire/token_cache.dart';
export 'src/wire/user_agent_wire.dart';
export 'src/wire/verbose_wire.dart';
