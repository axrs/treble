import 'dart:io';

import '../core/http_failure.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
import 'private_files.dart';
import 'unique_suffix.dart';

/// The file operations of a [StreamedResponse].
extension StreamedResponseFile on StreamedResponse {
  /// Writes the body to [file], and returns the number of bytes.
  ///
  /// The bytes go to the file as they arrive. Thus the full body is never
  /// in memory. The method writes to a temporary file in the same
  /// directory first. When the transfer is complete, it moves the temporary
  /// file to [file]. Thus [file] is never incomplete. If the transfer
  /// fails, this method deletes the temporary file, keeps a [file] that
  /// existed before, and returns the failure.
  ///
  /// Each call writes its own temporary file. Thus two calls for the same
  /// [file] do not mix their bytes. The file of the last complete transfer
  /// stays. On Windows, if two calls move their files at the same time, the
  /// second move can fail. Then that call returns a [SinkFailure], and
  /// [file] keeps the bytes of the other call.
  ///
  /// On Linux and macOS, the method keeps the mode of a [file] that exists.
  /// For example, a file with the mode `rw-------` keeps this mode. Thus the
  /// other users cannot read the new bytes. The method sets the
  /// mode of the temporary file before it writes the bytes. If the method
  /// cannot set the mode, it returns a [SinkFailure] and does not change
  /// [file]. A new [file] gets the default mode of the system.
  Future<Result<int>> saveTo(File file) async {
    final temp = File('${file.path}.part-${uniqueFileSuffix()}');
    final IOSink sink;
    var created = false;
    try {
      await temp.create(exclusive: true);
      created = true;
      if (!await _keepMode(file, temp)) {
        throw FileSystemException('The mode of the file cannot be kept.', temp.path);
      }
      sink = temp.openWrite();
    } on Object catch (error) {
      // Do not delete a file that a different call made.
      if (created) await _delete(temp);
      await discard();
      return Err(SinkFailure('The file cannot be opened.', cause: error));
    }
    final result = await pipe(sink);
    if (result.isErr) {
      await _delete(temp);
      return result;
    }
    try {
      await temp.rename(file.path);
      return result;
    } on Object catch (error) {
      await _delete(temp);
      return Err(SinkFailure('The file cannot be saved.', cause: error));
    }
  }

  /// If [file] exists, gives [temp] the mode of [file]. Returns `false` if
  /// the system refuses the change.
  ///
  /// The method copies only the bits that give access, `rwxrwxrwx`. It does
  /// not copy the set-user-ID, set-group-ID, and sticky bits.
  static Future<bool> _keepMode(File file, File temp) async {
    if (!posixModes) return true;
    final stat = await FileStat.stat(file.path);
    if (stat.type != FileSystemEntityType.file) return true;
    return setMode(temp.path, stat.mode & _access);
  }

  /// The bits of a mode that give access: `rwxrwxrwx`.
  static const int _access = 0x1ff; // 0o777

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on Object {
      // The file does not exist. No action.
    }
  }
}
