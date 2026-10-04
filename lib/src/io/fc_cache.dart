import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'private_files.dart';
import 'unique_suffix.dart';

/// A cache that keeps response bodies as files in a directory.
///
/// The name of each file is a hash of its label. Thus the file name does
/// not show a token in the label. A long label does not make a file name
/// that is too long.
///
/// The cache trusts each file in its directory. A program that can write to
/// the directory can change a kept body, and a program that can read it can
/// read each body. Thus use a directory that only your app can use. For
/// private data, give a [FcCache.new] `path` in a directory of your app.
///
/// On Linux and macOS, the cache protects its files from the other users:
///
/// - Each file gets the mode `rw-------`.
/// - A directory that the cache makes gets the mode `rwx------`. The
///   default directory also gets this mode if it exists already.
/// - The cache does not read or write a directory that a different user
///   owns, or that the group or the other users can write. Then [read]
///   gives `null` and [write] gives `false`. Thus a different user cannot
///   make the directory first and put a body in it.
///
/// The cache does not change the mode of a directory that you give, if it
/// exists already.
///
/// The default directory is `treble-fc-cache` in a directory of the user:
///
/// - On Linux, the cache directory of the user: `$XDG_CACHE_HOME`, or
///   `$HOME/.cache`. All users share the system temporary directory, `/tmp`.
///   There, a different user can make the directory first, and then read
///   and change its files. Without such a variable, for example in some
///   services, the cache uses the system temporary directory.
/// - On a different system, the system temporary directory. On Windows and
///   macOS, it is a directory of the user. On Android and iOS, it is a
///   directory of the app.
///
/// The cache is mutable, because it changes the file system. Each operation
/// is asynchronous, so that a large file does not stop the event loop.
///
/// Two caches with the same directory share their state in an isolate: the
/// sequence of the writes, and the flushes of `FcWire`. Thus `FcWire()`
/// with no cache, which makes a new cache in the default directory, works
/// with the other wires of that directory. Different isolates and different
/// processes do not share this state.
final class FcCache {
  /// Creates a cache in the directory [path].
  ///
  /// If [path] is `null`, the cache uses the default directory (see
  /// [FcCache]).
  FcCache({String? path})
    : _default = path == null,
      directory = Directory(
        path ??
            fcDefaultPath(
              linux: Platform.isLinux,
              environment: Platform.environment,
              temp: Directory.systemTemp.path,
              separator: Platform.pathSeparator,
            ),
      );

  /// The directory that contains the files.
  final Directory directory;

  /// Whether [directory] is the default directory, which only the cache uses.
  final bool _default;

  /// The mode of a directory that only its owner can use: `rwx------`.
  static const int _privateDirectory = 0x1c0; // 0o700

  /// The mode of a file that only its owner can read and write: `rw-------`.
  static const int _privateFile = 0x180; // 0o600

  /// Whether the cache can use [directory]. If [create] is `true`, makes a
  /// directory that does not exist.
  ///
  /// On Linux and macOS, the cache refuses a directory that a different
  /// user owns, or that the group or the other users can write. In such a
  /// directory, a different user can put a body that the cache gives to
  /// your app. A new directory, and the default directory, get the mode
  /// `rwx------`. Thus the other users cannot read the bodies.
  Future<bool> _ready({required bool create}) async {
    if (!posixModes) {
      if (create) await directory.create(recursive: true);
      return true;
    }
    final stat = await FileStat.stat(directory.path);
    if (stat.type == FileSystemEntityType.notFound) {
      if (!create) return false;
      await directory.create(recursive: true);
      // A different user can make the directory first. Then the change of
      // the mode fails, and the cache does not use it.
      return setMode(directory.path, _privateDirectory);
    }
    if (stat.type != FileSystemEntityType.directory) return false;
    final mode = stat.mode & 0xfff;
    if (mode & groupAndOthersWrite != 0) return false;
    // Only the owner can set the mode. The current mode changes nothing.
    if (!setMode(directory.path, mode)) return false;
    // An earlier version made the default directory with the mode of the
    // system, often `rwxr-xr-x`. Make it private.
    if (_default && mode & groupAndOthers != 0) return setMode(directory.path, _privateDirectory);
    return true;
  }

  /// Returns the body for [label], or `null` if the cache does not have it.
  ///
  /// The method reads the file asynchronously. Thus a large body does not
  /// stop the event loop.
  Future<List<int>?> read(String label) async {
    try {
      // Do not trust a body in a directory that a different user can change.
      if (!await _ready(create: false)) return null;
      return await _file(label).readAsBytes();
    } on FileSystemException {
      // The file does not exist, or it cannot be read.
      return null;
    }
  }

  /// Keeps [body] for [label]. Returns `false` if the file system fails.
  ///
  /// The writes of one label run one after the other, in the sequence of
  /// the calls. Thus two requests of the same address do not move their
  /// files to the same name at the same time.
  Future<bool> write(String label, List<int> body) {
    final name = _hash(label);
    final writing = _shared.writing;
    final previous = writing[name] ?? Future<void>.value();
    final next = previous.then((_) => _write(label, body));
    final done = next.then<void>((_) {}, onError: (Object _) {});
    writing[name] = done;
    unawaited(
      done.whenComplete(() {
        if (identical(writing[name], done)) writing.remove(name);
      }),
    );
    return next;
  }

  /// The state that this cache shares with each cache of the same
  /// directory.
  late final _Shared _shared = _Shared.of(directory);

  Future<bool> _write(String label, List<int> body) async {
    try {
      if (!await _ready(create: true)) return false;
      // Write a temporary file, and then move it. A move is atomic. Thus a
      // reader never gets a part of a body, also after a crash.
      final target = _file(label);
      // The isolates of one process can write the same label at the same
      // time. Thus each write has its own temporary file.
      final temp = File('${target.path}.tmp-${uniqueFileSuffix()}');
      try {
        // Only the user can read the file, also in a directory that the
        // other users can list. Set the mode before the body is in it.
        await temp.create(exclusive: true);
        if (!setMode(temp.path, _privateFile)) throw FileSystemException('The mode cannot be set.', temp.path);
        await temp.writeAsBytes(body, flush: true);
        await temp.rename(target.path);
      } on FileSystemException {
        await _delete(temp);
        rethrow;
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Removes the body for [label]. Returns `false` if the file system fails.
  Future<bool> remove(String label) async {
    final file = _file(label);
    await _delete(file);
    return !await _exists(file);
  }

  /// Removes all bodies. Returns `false` if the file system fails.
  ///
  /// The method removes only the files that the cache made. A different
  /// file in the [directory] stays. The directory also stays.
  Future<bool> invalidate() async {
    try {
      if (!await directory.exists()) return true;
      var removed = true;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!_name.hasMatch(entity.uri.pathSegments.last)) continue;
        await _delete(entity);
        // Another process can use the file. Then it stays.
        if (await _exists(entity)) removed = false;
      }
      return removed;
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // The file does not exist, or it is in use. No action.
    }
  }

  static Future<bool> _exists(File file) async {
    try {
      return await file.exists();
    } on FileSystemException {
      return true;
    }
  }

  /// The name of a file that the cache made: a hash, and for a temporary
  /// file, a suffix. The suffix of an earlier version has no count or no
  /// tag.
  static final RegExp _name = RegExp(r'^[0-9a-f]{32}(\.tmp-\d+-\d+(-\d+)?(-[0-9a-f]+)?)?$');

  File _file(String label) => File('${directory.path}${Platform.pathSeparator}${_hash(label)}');

  /// Returns a 128-bit hash of [label] as 32 hexadecimal digits.
  ///
  /// The hash is two 64-bit FNV-1a values with different start values.
  static String _hash(String label) {
    var first = 0xcbf29ce484222325;
    var second = 0x84222325cbf29ce4;
    const prime = 0x100000001b3;
    for (final byte in utf8.encode(label)) {
      first = (first ^ byte) * prime;
      second = (second ^ byte) * prime;
    }
    String half(int value) => value.toRadixString(16).padLeft(8, '0');
    String hex(int value) => '${half(value >>> 32)}${half(value & 0xffffffff)}';
    return '${hex(first)}${hex(second)}';
  }
}

/// Returns the default directory of [FcCache].
///
/// On Linux ([linux] is `true`), the directory is in `XDG_CACHE_HOME`, or
/// in `.cache` of `HOME`, from [environment]. The function uses a value only
/// if it is an absolute path. Else, and on other systems, the directory is
/// in [temp]. The public libraries do not export this function.
String fcDefaultPath({
  required bool linux,
  required Map<String, String> environment,
  required String temp,
  required String separator,
}) {
  String? base;
  if (linux) {
    final cache = environment['XDG_CACHE_HOME'];
    final home = environment['HOME'];
    if (cache != null && cache.startsWith('/')) {
      base = cache;
    } else if (home != null && home.startsWith('/')) {
      base = '$home/.cache';
    }
  }
  return '${base ?? temp}${separator}treble-fc-cache';
}

/// Returns the object that [cache] shares with each [FcCache] of the same
/// directory.
///
/// `FcWire` keeps its flush state for this object. The public libraries do
/// not export this function.
Object fcCacheKey(FcCache cache) => cache._shared;

/// The state of all caches of one directory in this isolate.
final class _Shared {
  _Shared._();

  /// Returns the state of [directory].
  static _Shared of(Directory directory) => _all.putIfAbsent(_key(directory), _Shared._);

  /// The state of each directory, by its normalized absolute path.
  static final Map<String, _Shared> _all = {};

  /// Returns the absolute path of [directory] with no `.` and `..`
  /// segments. Windows ignores letter case. Thus the path is in lower case
  /// there.
  static String _key(Directory directory) {
    final path = directory.absolute.uri.normalizePath().toFilePath();
    return Platform.isWindows ? path.toLowerCase() : path;
  }

  /// The last write of each file name that is not complete.
  final Map<String, Future<void>> writing = {};
}
