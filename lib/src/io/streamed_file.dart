import 'dart:io';

import '../core/http_failure.dart';
import '../core/result.dart';
import '../core/streamed_response.dart';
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
  Future<Result<int>> saveTo(File file) async {
    final temp = File('${file.path}.part-${uniqueFileSuffix()}');
    final IOSink sink;
    try {
      sink = temp.openWrite();
    } on Object catch (error) {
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

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on Object {
      // The file does not exist. No action.
    }
  }
}
