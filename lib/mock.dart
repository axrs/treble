/// The tools to test code that sends HTTP requests.
///
/// Use `MkWire` as the transport in a unit test. It gives prepared answers
/// and records the requests without a network. Use `FakeWire` for one fixed
/// response or a handler function.
library;

export 'src/mock/matchers.dart';
export 'src/mock/mk_answer.dart';
export 'src/mock/mk_container.dart';
export 'src/mock/mk_query.dart' hide decodeContent;
export 'src/mock/mk_wire.dart';
export 'src/transport/fake_wire.dart';
