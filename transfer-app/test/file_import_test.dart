import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/file_provider.dart';
import 'package:imagefind_transfer/src/file_worker.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/system_api.dart';
import 'package:imagefind_transfer/src/upload_api.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'file_worker_test.dart' show MemoryFiles;

class ImportFiles extends MemoryFiles {
  final reads = <String>[];
  UploadCancellationToken? cancelOnRead;
  @override
  Future<List<Map<String, dynamic>>> list(String path) async => [
    for (final entry in await super.list(path))
      {
        ...entry,
        'kind': entry['kind'] == 'folder'
            ? 'folder'
            : fileKind('${entry['name']}'),
      },
  ];
  @override
  Stream<List<int>> read(String path) async* {
    reads.add(path);
    yield files[path]!;
    cancelOnRead?.cancel();
    if (cancelOnRead != null) yield [4];
  }
}

class ImportApi extends TransferApi {
  bool verified = true;
  final proofs = <String, String>{};
  int directoryCalls = 0;
  @override
  Future<Map<String, dynamic>> map(
    String path, {
    String method = 'GET',
    dynamic data,
  }) async {
    if (path.endsWith('/directories')) {
      directoryCalls++;
      return {
        'directories': {
          for (final p in data['paths'] as List)
            p: {'collection_id': 'collection', 'parent_id': p},
        },
      };
    }
    if (path.endsWith('/verify-content')) {
      return {'verified': verified, 'sha256': proofs[path.split('/')[1]]};
    }
    throw StateError('Unexpected API call: $path');
  }
}

class ImportRunner extends FileTaskRunner {
  ImportRunner(
    super.store,
    super.save,
    super.api, {
    required super.openProvider,
  });
  bool failCleanup = false;
  @override
  Future<void> discardImportPayload(Map<String, dynamic> child) async {
    if (failCleanup) throw const FileSystemException('cleanup failed');
    await super.discardImportPayload(child);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late QueueStore store;
  late ImportFiles source;
  late ImportApi api;
  late ImportRunner runner;
  late Map<String, dynamic> row;
  late int free;
  const mb = 1024 * 1024;

  String childId(int index) =>
      sha256.convert('folder:$index'.codeUnits).toString().substring(0, 48);

  Future<void> run() =>
      runner.run(store.get('folder') ?? row, UploadCancellationToken());

  void complete(int index, {String status = 'registered'}) {
    final child = store.get(childId(index))!;
    child.addAll({
      'status': status,
      'organization_status': 'completed',
      'registration_id': 'registration-$index',
    });
    api.proofs['registration-$index'] = child['plain_sha'] as String;
    store.put(child);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('file-import-');
    store = QueueStore(sqlite3.open('${temp.path}/queue.sqlite'));
    source = ImportFiles()
      ..folders.add('/folder')
      ..files['/folder/1.mp4'] = [1, 2, 3]
      ..files['/folder/2.mp4'] = [4, 5, 6]
      ..files['/folder/notes.txt'] = [7];
    api = ImportApi();
    free = 1 << 40;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('imagefind/saf'),
      (_) async => free,
    );
    runner = ImportRunner(
      store,
      (r, s) {
        r['status'] = s;
        store.put(r);
      },
      api,
      openProvider: (_) async => source,
    );
    row = {
      'id': 'folder',
      'kind': 'file',
      'status': 'queued',
      'file_source': {'connection_id': 'source', 'path': '/'},
      'file_target': {'collection_id': 'collection'},
      'file_entries': [
        {'path': '/folder', 'name': 'folder', 'kind': 'folder'},
      ],
      'move': false,
    };
  });

  tearDown(() async {
    api.dio.close(force: true);
    store.close();
    await temp.delete(recursive: true);
  });

  test(
    'prepares one file, resumes without rereading, then releases before advancing',
    () async {
      await run();
      final first = store.get(childId(0))!;
      expect(source.reads, ['/folder/1.mp4']);
      expect(store.get(childId(1)), isNull);
      expect(store.get('folder')!['skipped_count'], 1);
      expect(first.containsKey('file_children'), false);
      await run();
      expect(source.reads, ['/folder/1.mp4']);
      expect(api.directoryCalls, 1);
      complete(0);
      await run();
      expect(await File(first['local_path'] as String).exists(), false);
      expect(source.reads, ['/folder/1.mp4', '/folder/2.mp4']);
      expect(store.get('folder')!['done'], 3);
      complete(1, status: 'deduplicated');
      await run();
      expect(store.get('folder')!['status'], 'completed');
      expect(store.get(childId(1))!['file_group_completed'], true);
      expect(source.files.length, 3);
    },
  );

  test('space depends on current file, not total folder size', () async {
    // Declared sizes avoid allocating huge fixtures. The source length check is
    // tested separately; this run deliberately stops after the first payload.
    source.files.remove('/folder/notes.txt');
    row['file_import_entries'] = [
      {
        'source': '/folder/1.mp4',
        'name': '1.mp4',
        'size': 3,
        'relativePath': 'folder',
      },
      {
        'source': '/folder/2.mp4',
        'name': '2.mp4',
        'size': 100 * mb,
        'relativePath': 'folder',
      },
    ];
    free = 32 * mb + 6;
    await run();
    expect(store.get(childId(0)), isNotNull);
    expect(store.get(childId(1)), isNull);
    complete(0);
    await expectLater(run(), throwsA(isA<FileSystemException>()));
    expect(source.reads, ['/folder/1.mp4']);
  });

  test(
    'restart keeps the current child and confirmed upload session',
    () async {
      await run();
      final child = store.get(childId(0))!;
      child.addAll({
        'status': 'paused',
        'registration_id': 'existing-registration',
        'cloud_session': {
          'fileId': 'existing-object',
          'parts': [1, 2],
        },
      });
      store.put(child);
      store.close();
      store = QueueStore(sqlite3.open('${temp.path}/queue.sqlite'));
      runner = ImportRunner(
        store,
        (r, s) {
          r['status'] = s;
          store.put(r);
        },
        api,
        openProvider: (_) async => source,
      );
      await run();
      expect(store.get(childId(0))!['cloud_session'], child['cloud_session']);
      expect(store.get(childId(0))!['status'], 'paused');
      expect(source.reads, ['/folder/1.mp4']);
      expect(store.get(childId(1)), isNull);
      expect(api.directoryCalls, 1);
    },
  );

  test(
    'restart discards an unpublished preparation before checking space',
    () async {
      final dir = await store.directory(childId(0));
      await File('${dir.path}/import').writeAsBytes([9, 9, 9]);
      await File('${dir.path}/import.part').writeAsBytes([9]);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            if (call.method == 'storageSpace') {
              expect(await dir.list().toList(), isEmpty);
              return free;
            }
            return null;
          });
      await run();
      expect(
        await File(
          store.get(childId(0))!['local_path'] as String,
        ).readAsBytes(),
        [1, 2, 3],
      );
    },
  );

  test(
    'parent cleanup removes unpublished payloads and retains existing children',
    () async {
      await run();
      final current = File(store.get(childId(0))!['local_path'] as String);
      final orphan = await store.directory(childId(1));
      await File('${orphan.path}/import').writeAsBytes([4, 5, 6]);
      await runner.cleanup(store.get('folder')!);
      expect(await orphan.exists(), false);
      expect(await current.exists(), true);
      expect(source.files.length, 3);
    },
  );

  test('failed child stops preparation and retry reuses its payload', () async {
    await run();
    final child = store.get(childId(0))!;
    child['status'] = 'failed';
    store.put(child);
    await expectLater(run(), throwsStateError);
    expect(source.reads.length, 1);
    child['status'] = 'queued';
    store.put(child);
    await run();
    expect(source.reads.length, 1);
    expect(store.get(childId(1)), isNull);
  });

  test('cleanup failure prevents preparation of the next file', () async {
    await run();
    complete(0);
    runner.failCleanup = true;
    await expectLater(run(), throwsA(isA<FileSystemException>()));
    expect(store.get(childId(1)), isNull);
    expect(source.reads.length, 1);
    runner.failCleanup = false;
    await run();
    expect(store.get(childId(1)), isNotNull);
  });

  test(
    'pause during preparation removes partial bytes and can restart',
    () async {
      final token = UploadCancellationToken();
      source.cancelOnRead = token;
      await expectLater(runner.run(row, token), throwsA(isA<UploadPaused>()));
      expect(store.get(childId(0)), isNull);
      final dir = await store.directory(childId(0));
      expect(await dir.list().toList(), isEmpty);
      source.cancelOnRead = null;
      await run();
      expect(store.get(childId(0)), isNotNull);
      expect(store.get(childId(1)), isNull);
    },
  );

  test(
    'changed source length does not publish a child or retain its payload',
    () async {
      row['file_import_entries'] = [
        {
          'source': '/folder/1.mp4',
          'name': '1.mp4',
          'size': 4,
          'relativePath': 'folder',
        },
      ];
      await expectLater(run(), throwsStateError);
      expect(store.get(childId(0)), isNull);
      expect(
        await (await store.directory(childId(0))).list().toList(),
        isEmpty,
      );
    },
  );

  test(
    'cut waits for every upload and verifies cloud content before deleting',
    () async {
      row['move'] = true;
      await run();
      complete(0);
      await run();
      expect(source.files.containsKey('/folder/1.mp4'), true);
      complete(1);
      api.verified = false;
      await expectLater(run(), throwsStateError);
      expect(source.files.length, 3);
      api.verified = true;
      await run();
      expect(source.files.keys, ['/folder/notes.txt']);
      expect(source.folders, contains('/folder'));
      expect(store.get('folder')!['status'], 'completed');
    },
  );

  test('cut retains a source changed after its upload', () async {
    row['move'] = true;
    await run();
    complete(0);
    await run();
    complete(1);
    source.files['/folder/1.mp4'] = [9, 9, 9];
    await expectLater(run(), throwsStateError);
    expect(source.files.length, 3);
  });

  test(
    'legacy queued payloads are reclaimed but started upload is preserved',
    () async {
      await run();
      final parent = store.get('folder')!..remove('file_import_incremental');
      final cache = await store.directory('folder');
      final first = store.get(childId(0))!;
      final original = first['local_path'];
      first['registration_id'] = 'already-started';
      first['cloud_session'] = {
        'fileId': 'remote',
        'parts': [1],
      };
      store.put(first);
      final legacy = File('${cache.path}/import_1');
      await legacy.writeAsBytes([4, 5, 6]);
      store.put({
        'id': childId(1),
        'kind': 'upload',
        'status': 'queued',
        'file_parent': 'folder',
        'local_path': legacy.path,
      });
      store.put(parent);
      final worker = TransferWorker(store)..closed = true;
      expect(worker.fileImportChildRunnable(store.get(childId(1))!), false);
      await run();
      expect(await legacy.exists(), false);
      expect(await File(original as String).exists(), true);
      expect(store.get(childId(0))!['cloud_session'], first['cloud_session']);
      expect(worker.fileImportChildRunnable(store.get(childId(1))!), false);
      complete(0);
      await run();
      expect(worker.fileImportChildRunnable(store.get(childId(1))!), true);
      expect(source.reads, ['/folder/1.mp4', '/folder/2.mp4']);
    },
  );

  test('local imports use one native staging copy', () async {
    runner = ImportRunner(
      store,
      (r, s) {
        r['status'] = s;
        store.put(r);
      },
      api,
      openProvider: (_) async => LocalDocumentProvider(),
    );
    row['file_import_entries'] = [
      {
        'source': 'content://video',
        'name': '1.mp4',
        'size': 3,
        'relativePath': '',
      },
    ];
    var stages = 0;
    late File staged;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
          call,
        ) async {
          if (call.method == 'storageSpace') return free;
          if (call.method == 'stageDocument') {
            stages++;
            expect((call.arguments as Map)['key'], childId(0));
            expect((call.arguments as Map)['requiredSpace'], 32 * mb + 6);
            staged = File((call.arguments as Map)['destinationPath'] as String);
            await staged.writeAsBytes([1, 2, 3]);
            return staged.path;
          }
          throw StateError('Unexpected native call: ${call.method}');
        });
    await run();
    expect(stages, 1);
    expect(store.get(childId(0))!['local_path'], staged.path);
    expect(await staged.readAsBytes(), [1, 2, 3]);
  });
}
