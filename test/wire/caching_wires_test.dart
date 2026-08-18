import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:treble/io.dart';
import 'package:treble/mock.dart';
import 'package:treble/treble.dart';
import 'package:treble/wires.dart';
import 'package:treble_http/treble_http.dart' show HttpWire;

void main() {
  final base = Uri.parse('https://api.test');

  late MkServerContainer container;

  setUp(() => container = MkServerContainer());
  tearDown(() => container.stop());

  Future<Uri> start() async => (await container.start()).valueOrNull!;

  Future<String?> body(Request request) async => (await request.fetch()).valueOrNull?.text.valueOrNull;

  group('CookieOptimizingWire', () {
    test('puts all cookies into one header', () async {
      container.next(MkAnswer());
      await Request(
        uri: await start(),
        headers: const Headers.empty()
            .add('Cookie', 'alpha=boom1')
            .add('Cookie', 'beta=some; gamma=')
            .add('cookie', 'alpha=boom5')
            .add('Accept', 'text/plain'),
        wire: const HttpWire(),
      ).through(CookieOptimizingWire.new).fetch();
      final query = container.take().valueOrNull!;
      expect(query.headers.values('Cookie'), ['beta=some; alpha=boom5']);
      expect(query, hasHeader('Accept', ['text/plain']));
    });

    test('sends no cookie header when all cookies are empty', () async {
      container.next(MkAnswer());
      await Request(
        uri: await start(),
        headers: Headers.of({'Cookie': 'alpha='}),
        wire: const HttpWire(),
      ).through(CookieOptimizingWire.new).fetch();
      expect(container.take().valueOrNull, hasHeader('Cookie', isEmpty));
    });

    test('CookieOptimizingWire keeps a cookie that has only a name', () async {
      final mock = MkWire()..next(MkAnswer());
      await Request(
        uri: base,
        headers: const Headers.empty().add('Cookie', 'flag; a=1;').add('Cookie', 'b=; a=2'),
        wire: mock,
      ).through(CookieOptimizingWire.new).fetch();
      expect(mock.take().valueOrNull?.headers.values('cookie'), ['flag; a=2']);
    });
  });

  group('FcWire', () {
    late Directory directory;
    late FcCache cache;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('treble-fc-test');
      cache = FcCache(path: directory.path);
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test('does not keep a response with Cache-Control: no-store', () async {
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Cache-Control': 'no-store'}), body: utf8.encode('one')))
        ..next(MkAnswer.text(200, 'two'));
      Request request() => Request(uri: base, wire: mock).through(FcWire.decorator(cache: cache));
      expect(await body(request()), 'one');
      expect(await body(request()), 'two');
      expect(await body(request()), 'two');
      expect(mock.queries, 2);
    });

    test('keeps a body in a file and uses it again', () async {
      container.next(MkAnswer.text(200, 'from server'));
      final request = Request(
        uri: (await start()).appendPath('a/b').queryParam('q', '*?'),
        wire: const HttpWire(),
      ).through((origin) => FcWire(origin, cache: cache));
      expect(await body(request), 'from server');
      expect(await body(request), 'from server');
      expect(container.queries, 1);
      expect(directory.listSync(), hasLength(1));
    });

    test(
      'does not keep a response that is not 200, or other methods',
      () async {
        container
          ..next(MkAnswer.text(404, 'absent'))
          ..next(MkAnswer.text(200, 'posted'))
          ..next(MkAnswer.text(200, 'present'));
        final request = Request(
          uri: await start(),
          wire: const HttpWire(),
        ).through((origin) => FcWire(origin, cache: cache));
        expect(await body(request), 'absent');
        expect(await body(request.copyWith(method: HttpMethod.post)), 'posted');
        expect(await body(request), 'present');
      },
    );

    test(
      'a request that matches the flush pattern empties the cache',
      () async {
        container
          ..next(MkAnswer.text(200, 'old'))
          ..next(MkAnswer())
          ..next(MkAnswer.text(200, 'new'));
        final get = Request(uri: await start(), wire: const HttpWire()).through(
          (origin) => FcWire(origin, flush: RegExp('flush'), cache: cache),
        );
        expect(await body(get), 'old');
        await get.copyWith(uri: get.uri.appendPath('flush'), method: HttpMethod.post).fetch();
        expect(await body(get), 'new');
      },
    );

    test('wires with their own FcCache of one directory share the flush', () async {
      // The origin reads the data when the GET arrives, and replies later.
      var version = 1;
      Completer<void>? gate;
      final origin = FakeWire.handler((request) async {
        if (request.method == HttpMethod.post) {
          version++;
          return Ok(DefaultResponse(status: 204));
        }
        final seen = version;
        await gate?.future;
        return Ok(DefaultResponse.text(status: 200, body: 'v$seen'));
      });
      Request request(HttpMethod method, {Pattern? flush}) => Request(
        uri: Uri.parse('https://api.test/item'),
        method: method,
        // Each wire makes its own cache, as FcWire() with no cache does.
        wire: FcWire(origin, flush: flush, cache: FcCache(path: directory.path)),
      );
      gate = Completer<void>();
      final slow = request(HttpMethod.get).fetch();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await request(HttpMethod.post, flush: RegExp('item')).fetch();
      gate.complete();
      gate = null;
      expect((await slow).valueOrNull?.text.valueOrNull, 'v1');
      // The old reply of the slow GET is not kept after the flush.
      expect((await request(HttpMethod.get).fetch()).valueOrNull?.text.valueOrNull, 'v2');
    });

    test('FcCache reads, writes, and invalidates', () async {
      expect(await cache.read('x'), isNull);
      expect(await cache.write('x', [1, 2]), isTrue);
      expect(await cache.read('x'), [1, 2]);
      expect(await cache.remove('x'), isTrue);
      expect(await cache.read('x'), isNull);
      expect(await cache.write('x', [1, 2]), isTrue);
      expect(await cache.invalidate(), isTrue);
      expect(await cache.read('x'), isNull);
      expect(FcCache().directory.path, contains('treble-fc-cache'));
    });

    test('keeps bodies apart for users that differ only by user information', () async {
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'alice'))
        ..next(MkAnswer.text(200, 'bob'));
      Future<String?> get(String info) async => (await Request(
        uri: Uri.parse('https://$info@api.test/me'),
        wire: mock,
      ).through(BasicAuthWire.new).through(FcWire.decorator(cache: cache)).fetch()).valueOrNull?.text.valueOrNull;
      expect(await get('alice:pw1'), 'alice');
      expect(await get('bob:pw2'), 'bob');
      expect(await get('alice:pw1'), 'alice');
      expect(mock.queries, 2);
      final names = directory.listSync().map((f) => f.uri.pathSegments.last);
      expect(names.any((name) => name.contains('pw')), isFalse);
    });

    test('a kept response has the headers of the response', () async {
      final mock = MkWire()
        ..next(
          MkAnswer(
            headers: Headers.of({'Content-Type': 'text/plain; charset=iso-8859-1', 'ETag': '"7"'}),
            body: latin1.encode('café'),
          ),
        );
      final request = Request(uri: base, wire: mock).through(FcWire.decorator(cache: cache));
      expect((await request.fetch()).valueOrNull?.text.valueOrNull, 'café');
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.text.valueOrNull, 'café');
      expect(hit.headers.first('etag'), '"7"');
      expect(mock.queries, 1);
    });

    test('reads a file of an earlier version as a body with no headers', () async {
      final request = Request(uri: base, wire: MkWire()).through(FcWire.decorator(cache: cache));
      await cache.write('${request.uri}\n', utf8.encode('old body'));
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.text.valueOrNull, 'old body');
      expect(hit.headers.isEmpty, isTrue);
    });

    test('FcWire does not write Set-Cookie to a file', () async {
      final dir = Directory.systemTemp.createTempSync('treble-fc-cookie');
      addTearDown(() => dir.deleteSync(recursive: true));
      final mock = MkWire()
        ..next(MkAnswer(headers: Headers.of({'Set-Cookie': 'session=SECRET', 'ETag': '"1"'}), body: [1]));
      final request = Request(uri: base, wire: mock).through(FcWire.decorator(cache: FcCache(path: dir.path)));
      await request.fetch();
      final file = dir.listSync().whereType<File>().single;
      expect(latin1.decode(file.readAsBytesSync()), isNot(contains('SECRET')));
      final hit = (await request.fetch()).valueOrNull!;
      expect(hit.headers.contains('set-cookie'), isFalse);
      expect(hit.headers.first('etag'), '"1"');
    });

    test('reads a cached body without blocking the event loop', () async {
      final wire = FakeWire(response: DefaultResponse(status: 200, bytes: List.filled(1024 * 1024, 7)));
      final request = Request(uri: base, wire: wire).through(FcWire.decorator(cache: cache));
      await request.fetch();
      var ticked = false;
      Timer.run(() => ticked = true);
      final hit = await request.fetch();
      expect(hit.valueOrNull?.bytes, hasLength(1024 * 1024));
      expect(ticked, isTrue);
    });

    test('concurrent writes of one label leave one file', () async {
      final written = await Future.wait([
        for (var i = 0; i < 10; i++) cache.write('a', [i]),
      ]);
      expect(written, everyElement(isTrue));
      expect(directory.listSync(), hasLength(1));
      expect(await cache.read('a'), hasLength(1));
    });
  });

  group('FcWire during and after a flush', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('treble-fc-during'));
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    var gets = 0;

    Api api(List<String> version) => Api(
      base: base,
      wire: FakeWire.handler((request) {
        if (request.method == HttpMethod.post) version[0] = 'new';
        if (request.method == HttpMethod.get) gets++;
        return Ok(DefaultResponse.text(status: 200, body: version.single));
      }),
    ).through(FcWire.decorator(flush: RegExp('save'), cache: FcCache(path: dir.path)));

    Future<String?> text(Future<Result<Response>> result) async => (await result).valueOrNull?.text.valueOrNull;

    test('a request that starts during a flush asks the origin, and the flush removes the file', () async {
      gets = 0;
      final client = api(['old']);
      expect(await text(client.get('item')), 'old');
      final flush = client.post('save');
      final during = client.get('item');
      await flush;
      await during;
      expect(gets, 2, reason: 'the request during the flush must not use the file');
      expect(dir.listSync(), isEmpty);
      expect(await text(client.get('item')), 'new');
    });

    test(
      'after a flush that cannot remove a file, the wire does not read the cache until a flush succeeds',
      () async {
        final version = ['old'];
        final client = api(version);
        expect(await text(client.get('item')), 'old');
        // An open file cannot be deleted on Windows.
        final kept = dir.listSync().whereType<File>().single;
        final handle = kept.openSync();
        await client.post('save');
        expect(kept.existsSync(), isTrue);
        expect(await text(client.get('item')), 'new');
        version[0] = 'newer';
        expect(await text(client.get('item')), 'newer');
        handle.closeSync();
        // The next request removes the files. Then the cache works again.
        expect(await text(client.get('item')), 'newer');
        version[0] = 'newest';
        expect(await text(client.get('item')), 'newer');
      },
      skip: Platform.isWindows ? false : 'Only Windows refuses to delete an open file.',
    );
  });

  group('FcCache file modes', skip: Platform.isLinux || Platform.isMacOS ? false : 'POSIX modes only', () {
    late Directory root;

    setUp(() => root = Directory.systemTemp.createTempSync('treble-fc-mode'));
    tearDown(() => root.deleteSync(recursive: true));

    int mode(FileSystemEntity entity) => entity.statSync().mode & 0x1ff;
    Future<void> chmod(String mode, Directory dir) async => expect((await Process.run('chmod', [mode, dir.path])).exitCode, 0);

    test('makes a new directory and its files private to the user', () async {
      final dir = Directory('${root.path}/a/b');
      final cache = FcCache(path: dir.path);
      expect(await cache.write('label', [1, 2, 3]), isTrue);
      expect(await cache.read('label'), [1, 2, 3]);
      expect(mode(dir), 0x1c0, reason: 'rwx------');
      final files = dir.listSync();
      expect(files, hasLength(1));
      expect(mode(files.single), 0x180, reason: 'rw-------');
    });

    test('keeps the mode of a directory that exists, and makes each file private', () async {
      final dir = Directory('${root.path}/given')..createSync();
      await chmod('755', dir);
      final cache = FcCache(path: dir.path);
      expect(await cache.write('label', [4]), isTrue);
      expect(await cache.read('label'), [4]);
      expect(mode(dir), 0x1ed, reason: 'rwxr-xr-x');
      expect(mode(dir.listSync().single), 0x180, reason: 'rw-------');
    });

    for (final shared in ['777', '1777', '775', '757']) {
      test('does not read or write a directory with mode $shared, which others can write', () async {
        final dir = Directory('${root.path}/shared');
        final cache = FcCache(path: dir.path);
        // A body that a different user puts in the directory.
        expect(await cache.write('label', [6]), isTrue);
        await chmod(shared, dir);
        expect(await cache.read('label'), isNull);
        expect(await cache.write('label', [7]), isFalse);
        final served = await Request(uri: base, wire: MkWire()..next(MkAnswer.text(200, 'server')))
            .through(FcWire.decorator(cache: cache))
            .fetch();
        expect(served.valueOrNull?.text.valueOrNull, 'server');
      });
    }
  });

  group('FcCache.invalidate', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('treble-fc-own'));
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('keeps the files and folders that the cache did not make', () async {
      final notes = File('${dir.path}/user-notes.txt')..writeAsStringSync('important');
      final hexLike = File('${dir.path}/${'a' * 31}')..writeAsStringSync('not a hash');
      final folder = Directory('${dir.path}/photos')..createSync();
      final cache = FcCache(path: dir.path);
      await cache.write('one', [1]);
      await cache.write('two', [2]);
      final temp = File('${dir.path}/${'0' * 32}.tmp-123-456')..writeAsBytesSync([9]);
      expect(await cache.invalidate(), isTrue);
      expect(await cache.read('one'), isNull);
      expect(await cache.read('two'), isNull);
      expect(temp.existsSync(), isFalse);
      expect(notes.readAsStringSync(), 'important');
      expect(hexLike.existsSync(), isTrue);
      expect(folder.existsSync(), isTrue);
    });

    test('an FcWire flush keeps the other files of the folder', () async {
      final notes = File('${dir.path}/user-notes.txt')..writeAsStringSync('important');
      final mock = MkWire()
        ..next(MkAnswer.text(200, 'body'))
        ..next(MkAnswer());
      final api = Api(base: Uri.parse('https://api.test'), wire: mock).through(
        FcWire.decorator(
          flush: RegExp('save'),
          cache: FcCache(path: dir.path),
        ),
      );
      await api.get('item');
      await api.post('save');
      expect(notes.existsSync(), isTrue);
    });

    test('removes the temporary files of each version of the cache', () async {
      final names = ['${'0' * 32}.tmp-1-2', '${'1' * 32}.tmp-1-2-3', '${'2' * 32}.tmp-1-2-3-0a1b2c3d'];
      final temps = [for (final name in names) File('${dir.path}/$name')..writeAsBytesSync([9])];
      expect(await FcCache(path: dir.path).invalidate(), isTrue);
      for (final temp in temps) {
        expect(temp.existsSync(), isFalse, reason: temp.path);
      }
    });

    test('two isolates that write one label do not mix their bytes', () async {
      final path = dir.path;
      await Future.wait([Isolate.run(_fcWriter(path, 1)), Isolate.run(_fcWriter(path, 2))]);
      final cache = FcCache(path: path);
      for (var i = 0; i < 50; i++) {
        final bytes = (await cache.read('label-$i'))!;
        expect(bytes.toSet(), hasLength(1), reason: 'label-$i');
        expect(bytes, hasLength(100000 + bytes.first), reason: 'label-$i');
      }
    });

    test('is true for a folder that does not exist', () async {
      expect(await FcCache(path: '${dir.path}/missing').invalidate(), isTrue);
    });
  });
}

/// Returns a task for an isolate that writes 50 labels to an [FcCache] in
/// [path]. Each body has only [byte], and a length of 100000 + [byte].
///
/// The task is made in a top-level function. Thus it captures only [path]
/// and [byte], which an isolate can receive.
Future<void> Function() _fcWriter(String path, int byte) => () async {
  final cache = FcCache(path: path);
  for (var i = 0; i < 50; i++) {
    await cache.write('label-$i', List.filled(100000 + byte, byte));
  }
};
