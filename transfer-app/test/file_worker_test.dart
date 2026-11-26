import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/file_provider.dart';
import 'package:imagefind_transfer/src/file_worker.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/system_api.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class MemoryFiles implements FileProvider {
  final files = <String, List<int>>{};
  final folders = <String>{'/'};
  bool corrupt = false, failCommit = false;
  @override
  Future<List<Map<String, dynamic>>> list(String path) async => [
    for (final name in folders.where((p) => p != path && parentPath(p) == path))
      {'path': name, 'name': name.split('/').last, 'kind': 'folder', 'size': 0},
    for (final entry in files.entries.where((e) => parentPath(e.key) == path))
      {
        'path': entry.key,
        'name': entry.key.split('/').last,
        'kind': 'file',
        'size': entry.value.length,
      },
  ];
  @override
  Future<Map<String, dynamic>?> stat(String path) async =>
      files.containsKey(path)
      ? {'size': files[path]!.length, 'modified': 1}
      : folders.contains(path)
      ? {'kind': 'folder', 'size': 0}
      : null;
  @override
  Stream<List<int>> read(String path) => Stream.value(files[path]!);
  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async {
    files[path] = await bytes.expand((v) => v).toList();
    if (corrupt) files[path] = [0];
  }

  @override
  Future<void> mkdir(String path) async {
    folders.add(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    if (failCommit) throw const FileSystemException('commit failed');
    if (files.containsKey(to)) throw StateError('no overwrite');
    files[to] = files.remove(from)!;
  }

  @override
  Future<void> delete(String path, bool directory) async {
    if (directory) {
      folders.remove(path);
    } else {
      files.remove(path);
    }
  }

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late QueueStore store;
  late MemoryFiles source, target;
  late FileTaskRunner runner;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('file-worker-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('imagefind/saf'),
      (_) async => 1 << 40,
    );
    store = QueueStore(sqlite3.openInMemory());
    source = MemoryFiles()..files['/a.txt'] = [1, 2, 3];
    target = MemoryFiles();
    runner = FileTaskRunner(
      store,
      (r, s) {
        r['status'] = s;
        store.put(r);
      },
      TransferApi(),
      openProvider: (l) async => l['connection_id'] == 'src' ? source : target,
    );
  });
  tearDown(() async {
    store.close();
    await temp.delete(recursive: true);
  });
  Map<String, dynamic> task({bool move = true, String conflict = 'rename'}) => {
    'id': 'test',
    'file_source': {'connection_id': 'src', 'path': '/'},
    'file_target': {'connection_id': 'dst', 'path': '/'},
    'move': move,
    'conflict': conflict,
    'file_entries': [
      {'path': '/a.txt', 'name': 'a.txt', 'kind': 'file', 'size': 3},
    ],
  };
  test('cut deletes only after destination passes full verification', () async {
    final row = task();
    await runner.run(row, UploadCancellationToken());
    expect(source.files, isEmpty);
    expect(target.files['/a.txt'], [1, 2, 3]);
    expect(row['status'], 'completed');
  });
  test(
    'corrupt destination retains source and never publishes final file',
    () async {
      target.corrupt = true;
      await expectLater(
        runner.run(task(), UploadCancellationToken()),
        throwsStateError,
      );
      expect(source.files['/a.txt'], [1, 2, 3]);
      expect(target.files.containsKey('/a.txt'), false);
    },
  );
  test('commit failure can resume without source loss', () async {
    target.failCommit = true;
    final row = task();
    await expectLater(
      runner.run(row, UploadCancellationToken()),
      throwsA(isA<FileSystemException>()),
    );
    expect(source.files.containsKey('/a.txt'), true);
    target.failCommit = false;
    await runner.run(store.get('test')!, UploadCancellationToken());
    expect(target.files['/a.txt'], [1, 2, 3]);
    expect(source.files, isEmpty);
  });
  test('skip preserves both source and existing destination', () async {
    target.files['/a.txt'] = [9];
    final row = task(conflict: 'skip');
    await runner.run(row, UploadCancellationToken());
    expect(source.files['/a.txt'], [1, 2, 3]);
    expect(target.files['/a.txt'], [9]);
    expect(row['skipped_count'], 1);
  });
  test('empty directories and non-media files survive copy', () async {
    source.folders.add('/empty');
    final row = task(move: false);
    (row['file_entries'] as List).add({
      'path': '/empty',
      'name': 'empty',
      'kind': 'folder',
    });
    await runner.run(row, UploadCancellationToken());
    expect(target.folders, contains('/empty'));
    expect(target.files['/a.txt'], [1, 2, 3]);
    expect(source.files, isNotEmpty);
  });
  test(
    'local destinations use the authorized directory instead of the remote path',
    () async {
      target.folders.add('/authorized');
      final row = task(move: false);
      row['file_target'] = {'local': true, 'uri': '/authorized', 'path': '/'};
      await runner.run(row, UploadCancellationToken());
      expect(target.files['/authorized/a.txt'], [1, 2, 3]);
      expect(target.files.containsKey('/a.txt'), false);
    },
  );
}
