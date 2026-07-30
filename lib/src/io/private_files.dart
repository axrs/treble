import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// Whether the system uses POSIX file modes that other users can read.
///
/// On Android and iOS, each app has its own directories. On Windows, the
/// temporary directory belongs to the user. Thus the functions of this file
/// have no effect there.
final bool posixModes = Platform.isLinux || Platform.isMacOS;

/// The bits of a mode that give access to the group and to other users.
const int groupAndOthers = 0x3f; // 0o077

/// The bits of a mode that let the group and other users write.
const int groupAndOthersWrite = 0x12; // 0o022

/// Sets the mode of the file or directory at [path] to [mode].
///
/// Returns `false` if the system refuses, for example because a different
/// user owns the file. Only the owner, or `root`, can change a mode. Thus
/// a call with the current mode tells if the user owns the file, and
/// changes nothing. The public libraries do not export this function.
bool setMode(String path, int mode) {
  if (!posixModes) return true;
  final bytes = [...utf8.encode(path), 0];
  final pointer = _malloc(bytes.length);
  if (pointer.address == 0) return false;
  try {
    pointer.asTypedList(bytes.length).setAll(0, bytes);
    return _chmod(pointer, mode) == 0;
  } finally {
    _free(pointer);
  }
}

final DynamicLibrary _libc = DynamicLibrary.process();

final int Function(Pointer<Uint8> path, int mode) _chmod = _libc
    .lookupFunction<Int32 Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('chmod');

final Pointer<Uint8> Function(int size) _malloc = _libc
    .lookupFunction<Pointer<Uint8> Function(IntPtr), Pointer<Uint8> Function(int)>('malloc');

final void Function(Pointer<Uint8> pointer) _free = _libc
    .lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');
