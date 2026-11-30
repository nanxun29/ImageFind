import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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

class ImportWorker extends TransferWorker {
  ImportWorker(super.store);
  @override
  String? ownershipIssue(Map<String, dynamic> row) => null;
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

  Future<void> prepare(int index, [UploadCancellationToken? token]) =>
      runner.prepareImportChild(
        store.get(childId(index))!,
        token ?? UploadCancellationToken(),
      );

  test('publishes all children without reading or staging payloads', () async {
    await run();
    expect(source.reads, isEmpty);
    expect(store.get('folder')!['file_children'], [childId(0), childId(1)]);
    expect(store.get(childId(0))!['name'], '1.mp4');
    expect(store.get(childId(1))!['name'], '2.mp4');
    expect(store.get(childId(0))!['local_path'], isNull);
    expect(store.get('folder')!['skipped_count'], 1);
    await prepare(0);
    final first = store.get(childId(0))!;
    await prepare(0);
    expect(source.reads, ['/folder/1.mp4']);
    complete(0);
    await run();
    expect(await File(first['local_path'] as String).exists(), false);
    await prepare(1);
    complete(1, status: 'deduplicated');
    await run();
    expect(store.get('folder')!['status'], 'completed');
    expect(store.get(childId(1))!['file_group_completed'], true);
    expect(source.files.length, 3);
  });

  test(
    'cold startup materializes legacy manifest without source reads or a new add',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      row.addAll({
        'status': 'paused',
        'file_import_entries': [
          {
            'source': '/folder/1.mp4',
            'name': '1.mp4',
            'size': 3,
            'relativePath': 'folder',
          },
          {
            'source': '/folder/2.mp4',
            'name': '2.mp4',
            'size': 3,
            'relativePath': 'folder',
          },
        ],
        'file_import_directories': {
          'folder': {'collection_id': 'original', 'parent_id': 'group'},
        },
      });
      store.put(row);
      final worker = TransferWorker(store)..closed = true;
      await worker.initialize();
      worker.timer?.cancel();
      expect(store.get(childId(0))!['collection_id'], 'original');
      expect(store.get(childId(1))!['collection_parent_id'], 'group');
      expect(store.get('folder')!['status'], 'paused');
      expect(source.reads, isEmpty);
      expect(worker.fileImportChildRunnable(store.get(childId(1))!), false);
    },
  );

  test(
    'large nested manifest survives restart and retains destinations',
    () async {
      row['file_import_entries'] = [
        for (var n = 0; n < 500; n++)
          {
            'source': '/folder/$n.mp4',
            'name': '$n.mp4',
            'size': n + 1,
            'relativePath': 'folder/sub',
          },
      ];
      await run();
      expect(store.all().length, 501);
      expect(source.reads, isEmpty);
      final first = store.get(childId(0))!;
      first['status'] = 'paused';
      first['cloud_session'] = {
        'fileId': 'existing',
        'parts': [1, 2],
      };
      first['collection_id'] = 'original';
      store.put(first);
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
      expect(store.all().length, 501);
      expect(store.get(childId(0))!['cloud_session'], first['cloud_session']);
      expect(store.get(childId(0))!['collection_id'], 'original');
      expect(store.get(childId(0))!['status'], 'paused');
      expect(api.directoryCalls, 1);
    },
  );

  test('space checked for admitted file rather than entire manifest', () async {
    row['file_import_entries'] = [
      {
        'source': '/folder/1.mp4',
        'name': '1.mp4',
        'size': 3,
        'relativePath': '',
      },
      {
        'source': '/folder/2.mp4',
        'name': '2.mp4',
        'size': 100 * mb,
        'relativePath': '',
      },
    ];
    free = 32 * mb + 6;
    await run();
    expect(store.get(childId(1)), isNotNull);
    await prepare(0);
    await expectLater(prepare(1), throwsA(isA<FileSystemException>()));
    expect(source.reads, ['/folder/1.mp4']);
  });

  test(
    'failed child does not stop other files and retry keeps its payload',
    () async {
      await run();
      await prepare(0);
      final child = store.get(childId(0))!..['status'] = 'failed';
      store.put(child);
      await run();
      expect(store.get('folder')!['status'], 'file_waiting');
      expect(store.get('folder')!['failed_children'], 1);
      await prepare(1);
      complete(1);
      await run();
      final worker = ImportWorker(store)..closed = true;
      await worker.handle('command', {
        'action': 'retryFailed',
        'key': 'folder',
      });
      await prepare(0);
      expect(store.get(childId(0))!['status'], 'queued');
      expect(source.reads, ['/folder/1.mp4', '/folder/2.mp4']);
    },
  );

  test('pause during staging cleans partial file and can resume', () async {
    await run();
    final token = UploadCancellationToken();
    source.cancelOnRead = token;
    await expectLater(prepare(0, token), throwsA(isA<UploadPaused>()));
    final dir = await store.directory(childId(0));
    expect(await dir.list().toList(), isEmpty);
    source.cancelOnRead = null;
    await prepare(0);
    expect(store.get(childId(0))!['file_import_ready'], true);
  });

  test(
    'lost pre-encryption payload is reopened without replacing its registration or content',
    () async {
      await run();
      await prepare(0);
      final child = store.get(childId(0))!;
      child['registration_id'] = 'original-registration';
      child['file_import_ready'] = false;
      store.put(child);
      await File(child['local_path'] as String).delete();
      await prepare(0);
      final restored = store.get(childId(0))!;
      expect(restored['registration_id'], 'original-registration');
      expect(restored['plain_sha'], child['plain_sha']);
      restored['file_import_ready'] = false;
      store.put(restored);
      await File(restored['local_path'] as String).delete();
      source.files['/folder/1.mp4'] = [9, 9, 9];
      await expectLater(prepare(0), throwsStateError);
      expect(store.get(childId(0))!['plain_sha'], child['plain_sha']);
    },
  );

  test(
    'changed source retains manifest but does not retain corrupt payload',
    () async {
      await run();
      source.files['/folder/1.mp4'] = [9];
      await expectLater(prepare(0), throwsStateError);
      expect(store.get(childId(0)), isNotNull);
      expect(
        await (await store.directory(childId(0))).list().toList(),
        isEmpty,
      );
    },
  );

  test('unpublished orphan reclaimed before space check', () async {
    await run();
    final dir = await store.directory(childId(0));
    await File('${dir.path}/import').writeAsBytes([9]);
    await File('${dir.path}/import.part').writeAsBytes([9]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
          _,
        ) async {
          expect(await dir.list().toList(), isEmpty);
          return free;
        });
    await prepare(0);
    expect(
      await File(store.get(childId(0))!['local_path'] as String).readAsBytes(),
      [1, 2, 3],
    );
  });

  test(
    'cut waits for all uploads and verifies content before source deletion',
    () async {
      row['move'] = true;
      await run();
      await prepare(0);
      complete(0);
      await run();
      expect(source.files.length, 3);
      await prepare(1);
      complete(1);
      api.verified = false;
      await expectLater(run(), throwsStateError);
      expect(source.files.length, 3);
      api.verified = true;
      await run();
      expect(source.files.keys, ['/folder/notes.txt']);
      expect(store.get('folder')!['status'], 'completed');
    },
  );

  test('cut protects source replaced after upload', () async {
    row['move'] = true;
    await run();
    await prepare(0);
    await prepare(1);
    complete(0);
    complete(1);
    source.files['/folder/1.mp4'] = [9, 9, 9];
    await expectLater(run(), throwsStateError);
    expect(source.files.length, 3);
  });

  test(
    'legacy migration reclaims unstarted payloads and preserves session',
    () async {
      await run();
      await prepare(0);
      await prepare(1);
      final parent = store.get('folder')!..remove('file_import_incremental');
      store.put(parent);
      final first = store.get(childId(0))!
        ..['cloud_session'] = {
          'parts': [1],
          'fileId': 'object',
        };
      first['registration_id'] = 'registered';
      store.put(first);
      final second = store.get(childId(1))!;
      final original = second['local_path'] as String;
      await run();
      expect(await File(original).exists(), false);
      expect(store.get(childId(0))!['cloud_session'], first['cloud_session']);
      expect(store.get(childId(1))!['file_import_ready'], false);
      expect(store.get(childId(1))!['file_import_source'], isNotNull);
      await prepare(1);
      expect(store.get(childId(1))!['file_import_ready'], true);
    },
  );

  test('local import uses native staging only after file admission', () async {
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
          call,
        ) async {
          if (call.method == 'storageSpace') return free;
          if (call.method == 'stageDocument') {
            stages++;
            final path = (call.arguments as Map)['destinationPath'] as String;
            await File(path).writeAsBytes([1, 2, 3]);
            return path;
          }
          return null;
        });
    await run();
    expect(stages, 0);
    await prepare(0);
    expect(stages, 1);
  });
}
