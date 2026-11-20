import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'package:imagefind_transfer/src/upload_api.dart';
import 'package:imagefind_transfer/src/media_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late QueueStore store;
  late TransferWorker worker;
  late List<MethodCall> calls;
  var failCommit = false;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = QueueStore(sqlite3.openInMemory());
    worker = TransferWorker(store);
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagefind/transfer_worker'),
          (_) async => null,
        );
    failCommit = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
          call,
        ) async {
          calls.add(call);
          switch (call.method) {
            case 'archiveExtract':
              return [
                {
                  'kind': 'folder',
                  'name': 'folder',
                  'archive_path': 'folder',
                  'size': 0,
                },
                {
                  'kind': 'image',
                  'name': 'photo.heic',
                  'archive_path': 'folder/photo.heic',
                  'relativePath': 'folder',
                  'uri': '/staged/photo',
                  'size': 10,
                  'sha256': 'hash',
                },
                {
                  'kind': 'file',
                  'name': 'notes.txt',
                  'archive_path': 'folder/notes.txt',
                  'relativePath': 'folder',
                  'uri': '/staged/notes',
                  'size': 2,
                  'sha256': 'notes-hash',
                },
              ];
            case 'copyVideo':
              if ((call.arguments as Map)['name'] == 'notes.txt')
                return {'skipped': true, 'size': 0};
              return {'uri': 'content://target/photo', 'size': 10};
            case 'archiveCommit':
              if (failCommit)
                throw PlatformException(code: 'changed', message: '原包已变化');
              return {'committed': true};
            default:
              return null;
          }
        });
  });
  tearDown(() => store.close());

  Map<String, dynamic> group(bool move) => {
    'id': 'archive-task',
    'kind': 'archive',
    'status': 'queued',
    'archive_id': 'archive',
    'archive_paths': ['folder'],
    'target_local': true,
    'target_uri': 'content://target',
    'move': move,
    'conflict': 'skip',
    'done': 0,
    'size': 0,
  };

  test('image rows are files and retain real MIME', () {
    expect(isDirectoryRow({'kind': 'image'}), false);
    expect(isMediaRow({'kind': 'image'}), true);
    expect(fileMime('photo.HEIC'), 'image/heif');
    expect(fileMime('notes.txt'), 'application/octet-stream');
  });
  test('copy never rewrites the original archive', () async {
    final row = group(false);
    store.put(row);
    await worker.run(row, UploadCancellationToken());
    expect(store.get('archive-task')!['status'], 'completed');
    expect(calls.where((call) => call.method == 'archiveCommit'), isEmpty);
  });
  test(
    'cut removes only verified copies and retains skipped descendants',
    () async {
      final row = group(true);
      store.put(row);
      await worker.run(row, UploadCancellationToken());
      final commit =
          calls.singleWhere((call) => call.method == 'archiveCommit').arguments
              as Map;
      expect(commit['paths'], ['folder/photo.heic']);
      expect(
        (commit['target_proofs'] as List).single['uri'],
        'content://target/photo',
      );
      expect(store.get('archive-task')!['skipped_count'], 1);
      expect(
        calls.indexWhere((c) => c.method == 'copyVideo'),
        lessThan(calls.indexWhere((c) => c.method == 'archiveCommit')),
      );
    },
  );
  test(
    'failed rewrite retains copy receipts and failed group for recovery',
    () async {
      failCommit = true;
      final row = group(true);
      store.put(row);
      await worker.run(row, UploadCancellationToken());
      final saved = store.get('archive-task')!;
      expect(saved['status'], 'failed');
      expect(saved['archive_remove'], ['folder/photo.heic']);
      expect((saved['archive_outputs'] as List), hasLength(1));
    },
  );
  test('unfinished archive child cannot be cleared as history', () {
    expect(
      clearableTransferHistory({
        'status': 'registered',
        'video_id': 'v',
        'organization_status': 'completed',
        'archive_parent': 'p',
      }),
      false,
    );
  });
}
