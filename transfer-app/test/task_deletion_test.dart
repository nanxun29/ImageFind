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
}
