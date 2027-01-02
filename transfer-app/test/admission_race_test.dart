import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'package:imagefind_transfer/src/upload_api.dart';
import 'package:imagefind_transfer/src/system_api.dart';

class ReceiptApi extends TransferApi {
  final calls = <String>[];
  bool verified = true;
  @override
  Future<Map<String, dynamic>> map(
    String path, {
    String method = 'GET',
    dynamic data,
  }) async {
    calls.add(path);
    if (path == 'direct-transfers/receipt')
      return {
        'id': 'receipt',
        'status': 'deduplicated',
        'plaintext_size': 8,
        'target_key': 'original.mp4',
        'video_id': 'video',
        'organization_status': 'completed',
      };
    if (path == 'direct-transfers/receipt/verify-content')
      return {'verified': verified, 'sha256': 'original-sha'};
    throw StateError('Unexpected upload or encryption request: $path');
  }
}

class AdmissionWorker extends TransferWorker {
  AdmissionWorker(super.store);
  final started = <String>[];
  @override
  String? blocked(Map<String, dynamic> row) => null;
  @override
  Future<void> run(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    started.add('${row['id']}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final terminal in [
    'deduplicated',
    'registered',
    'cancelled',
    'deleting',
  ]) {
    test(
      'fresh $terminal state survives an older admission snapshot',
      () async {
        final dir = await Directory.systemTemp.createTemp('admission-');
        final store = QueueStore(sqlite3.openInMemory());
        final worker = AdmissionWorker(store)..parallelFiles = 2;
        addTearDown(() async {
          worker.closed = true;
          worker.api.dio.close(force: true);
          store.close();
          await dir.delete(recursive: true);
        });
        store.put({
          'id': 'early',
          'kind': 'upload',
          'status': 'queued',
          'size': 1,
          'file_import_source': {'local': true},
        });
        store.put({
          'id': 'late',
          'kind': 'upload',
          'status': 'uploading',
          'size': 1,
        });
        worker.running['late'] = UploadCancellationToken();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.path,
        );
        messenger.setMockMethodCallHandler(workerChannel, (_) async => null);
        messenger.setMockMethodCallHandler(
          const MethodChannel('imagefind/saf'),
          (_) async {
            store.put({
              ...store.get('late')!,
              'status': terminal,
              'done': 1,
              'registration_id': 'original-receipt',
            });
            worker.running.remove('late');
            return 1 << 40;
          },
        );
        await worker.tick();
        expect(worker.started, ['early']);
        expect(store.get('late')!['status'], terminal);
      },
    );
  }

  test('large parent gate never decodes its manifest per child', () {
    final store = QueueStore(sqlite3.openInMemory());
    addTearDown(store.close);
    store.put({
      'id': 'parent',
      'kind': 'file',
      'status': 'paused',
      'file_import_entries': List.generate(10000, (i) => {'name': '$i.mp4'}),
      'file_import_incremental': true,
    });
    final worker = TransferWorker(store);
    addTearDown(() => worker.api.dio.close(force: true));
    final before = store.fullReads;
    for (var i = 0; i < 10000; i++) {
      expect(
        worker.fileImportChildRunnable({
          'id': '$i',
          'file_parent': 'parent',
          'file_import_ready': true,
        }),
        false,
      );
    }
    expect(store.fullReads, before);
  });

  test(
    'late pause cannot turn a committed deduplication into an upload',
    () async {
      final store = QueueStore(sqlite3.openInMemory());
      addTearDown(store.close);
      final worker = TransferWorker(store);
      addTearDown(() => worker.api.dio.close(force: true));
      final stale = {'id': 'child', 'kind': 'upload', 'status': 'preparing'};
      store.put({
        ...stale,
        'status': 'deduplicated',
        'registration_id': 'receipt',
        'done': 8,
      });
      await worker.change(stale, 'paused');
      worker.save(stale, status: 'preparing');
      expect(store.get('child')!['status'], 'deduplicated');
      expect(store.get('child')!['registration_id'], 'receipt');
    },
  );
  for (final verified in [true, false]) {
    test('receipt recovery verifies original content: $verified', () async {
      final store = QueueStore(sqlite3.openInMemory());
      addTearDown(store.close);
      final api = ReceiptApi()..verified = verified;
      addTearDown(() => api.dio.close(force: true));
      final worker = TransferWorker(store, api: api);
      store.put({
        'id': 'child',
        'kind': 'upload',
        'status': 'queued',
        'size': 8,
        'done': 8,
        'registration_id': 'receipt',
        'plain_sha': 'original-sha',
        'existing_path': 'original.mp4',
      });
      await worker.run(store.get('child')!, UploadCancellationToken());
      expect(api.calls, [
        'direct-transfers/receipt',
        'direct-transfers/receipt/verify-content',
      ]);
      expect(
        store.get('child')!['status'],
        verified ? 'deduplicated' : 'failed',
      );
      expect(store.get('child')!['registration_id'], 'receipt');
      expect(store.get('child')!['key_version'], isNull);
    });
  }
  test('last organization completion wakes a waiting parent', () {
    final store = QueueStore(sqlite3.openInMemory());
    addTearDown(store.close);
    final worker = TransferWorker(store);
    addTearDown(() => worker.api.dio.close(force: true));
    store.put({
      'id': 'parent',
      'kind': 'file',
      'status': 'file_waiting',
      'file_import_manifest_ready': true,
      'file_import_incremental': true,
      'file_import_entries': [{}],
      'failed_children': 0,
    });
    store.put({
      'id': 'child',
      'kind': 'upload',
      'status': 'registered',
      'file_parent': 'parent',
      'organization_status': 'pending',
    });
    worker.reconcileParents();
    expect(store.get('parent')!['status'], 'file_waiting');
    final before = store.fullReads;
    for (var n = 0; n < 100; n++) worker.reconcileParents();
    expect(store.fullReads, before);
    store.put({...store.get('child')!, 'organization_status': 'completed'});
    worker.reconcileParents();
    expect(store.get('parent')!['status'], 'queued');
    store.put({...store.get('parent')!, 'status': 'file_waiting'});
    worker.reconcileParents();
    expect(store.get('parent')!['status'], 'queued');
  });
  test(
    'claim observes a concurrency reduction during asynchronous preparation',
    () {
      final store = QueueStore(sqlite3.openInMemory());
      addTearDown(store.close);
      final worker = AdmissionWorker(store)..parallelFiles = 2;
      addTearDown(() => worker.api.dio.close(force: true));
      store.put({'id': 'active', 'kind': 'upload', 'status': 'uploading'});
      worker.running['active'] = UploadCancellationToken();
      expect(worker.admissionSlotAvailable({'kind': 'upload'}), true);
      worker.parallelFiles = 1;
      expect(worker.admissionSlotAvailable({'kind': 'upload'}), false);
    },
  );
  for (final count in [1000, 5000, 10000]) {
    test(
      '$count queued children behind a parent gate avoid full payload reads',
      () async {
        final store = QueueStore(sqlite3.openInMemory());
        addTearDown(store.close);
        final worker = AdmissionWorker(store);
        addTearDown(() => worker.api.dio.close(force: true));
        store.transaction(() {
          store.put({
            'id': 'p',
            'kind': 'file',
            'status': 'paused',
            'file_import_entries': List.generate(
              count,
              (i) => {'name': '$i.mp4'},
            ),
            'file_import_incremental': true,
            'failed_children': 0,
          });
          for (var i = 0; i < count; i++) {
            store.put({
              'id': 'c$i',
              'kind': 'upload',
              'status': 'queued',
              'file_parent': 'p',
              'file_import_ready': true,
              'size': 8,
              'cloud_session': {'parts': List.generate(100, (i) => i)},
            });
          }
        });
        worker.reconcileParents();
        final reads = store.fullReads;
        await worker.tick();
        expect(worker.started, isEmpty);
        expect(store.fullReads, reads);
        expect(worker.tickDiagnostics.last['candidates'], count);
      },
    );
  }
}
