import 'dart:io';
import 'dart:math';

/// Returns a text that is different for each call in this process, for the
/// name of a temporary file.
///
/// The text is the process id, the time, a count of the calls in this
/// isolate, and a random tag of this isolate. The clock can give the same
/// time to many calls, for example on Windows. The isolates of one process
/// have the same process id and their own counts. Thus the random tag keeps
/// the names of different isolates apart.
///
/// The public libraries do not export this function.
String uniqueFileSuffix() => '$pid-${DateTime.now().microsecondsSinceEpoch}-${_calls++}-$_isolateTag';

int _calls = 0;

/// A random tag for this isolate. Each isolate has its own value.
final String _isolateTag = Random.secure().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
