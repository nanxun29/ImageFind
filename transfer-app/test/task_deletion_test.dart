import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late QueueStore store;
  late TransferWorker worker;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('transfer-delete-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => temp.path,
        );
    store = QueueStore(sqlite3.openInMemory());
    worker = TransferWorker(store);
  });
  tearDown(() async {
    store.close();
    await temp.delete(recursive: true);
  });

  for (final deleteLocal in [false, true]) {
    test(
      'delete download preserves finished video unless explicitly selected: $deleteLocal',
      () async {
        final directory = await store.directory('task');
        final video = File('${directory.path}/video.mp4');
        await video.writeAsString('finished-video');
        await File(
          '${directory.path}/download.part',
        ).writeAsString('temporary');
        final row = <String, dynamic>{
          'id': 'task',
          'kind': 'download',
          'name': 'video.mp4',
          'status': 'deleting',
          'download_path': video.path,
          'delete_local': deleteLocal,
        };
        store.put(row);
        await worker.deleteTask(row);
        expect(store.get('task'), isNull);
        expect(await directory.exists(), false);
        final retained = File('${temp.path}/downloads/task-video.mp4');
        expect(await retained.exists(), !deleteLocal);
        if (!deleteLocal)
          expect(await retained.readAsString(), 'finished-video');
      },
    );
  }

  test(
    'stale worker callback cannot restore deleted task or clear deletion choice',
    () {
      final row = <String, dynamic>{
        'id': 'task',
        'kind': 'download',
        'status': 'downloading',
      };
      store.put({
        ...row,
        'status': 'deleting',
        'delete_local': true,
        'status_before_delete': 'downloading',
      });
      worker.save(row, status: 'completed');
      expect(store.get('task')!['status'], 'deleting');
      expect(store.get('task')!['delete_local'], true);
      store.delete('task');
      worker.save(row, status: 'completed');
      expect(store.get('task'), isNull);
    },
  );

  test(
    'clear history preserves active work and keeps successful downloads',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(workerChannel, (_) async => null);
      addTearDown(
        () => messenger.setMockMethodCallHandler(workerChannel, null),
      );
      final directory = await store.directory('done');
      final file = File('${directory.path}/video.mp4');
      await file.writeAsString('finished');
      store.put({
        'id': 'done',
        'kind': 'download',
        'status': 'completed',
        'name': 'video.mp4',
        'download_path': file.path,
      });
      store.put({'id': 'paused', 'kind': 'download', 'status': 'paused'});
      store.put({'id': 'indexing', 'kind': 'upload', 'status': 'registered'});
      store.put({
        'id': 'failed',
        'kind': 'upload',
        'status': 'failed',
        'server': 'another-server',
      });
      worker.visible = true;
      final result = await worker.handle('command', {
        'action': 'clearHistory',
        'keys': ['done', 'paused', 'indexing', 'failed'],
      });
      expect(result, {'cleared': 1, 'pending': 1});
      expect(store.get('paused')!['status'], 'paused');
      expect(store.get('indexing')!['status'], 'registered');
      expect(store.get('failed')!['history_hidden'], true);
      expect(
        await File('${temp.path}/downloads/done-video.mp4').readAsString(),
        'finished',
      );
    },
  );

  test(
    'successful retry clears transfer error and keeps organization failure',
    () {
      final row = <String, dynamic>{
        'id': 'upload',
        'status': 'registering',
        'error': 'old network failure',
        'retries': 2,
        'retry_at': 1,
        'organization_error': 'target removed',
      };
      store.put(row);
      worker.save(row, status: 'registered');
      expect(store.get('upload'), {
        'id': 'upload',
        'status': 'registered',
        'organization_error': 'target removed',
        'speed': null,
        'speed_sample_at': null,
        'cellular': null,
      });
    },
  );
}
