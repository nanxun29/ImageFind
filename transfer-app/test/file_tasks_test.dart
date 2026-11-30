import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late QueueStore store;
  late TransferWorker worker;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('file-task-');
    store = QueueStore(sqlite3.openInMemory());
    worker = TransferWorker(store);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagefind/transfer_worker'),
          (_) async => null,
        );
  });
  tearDown(() async {
    store.close();
    await temp.delete(recursive: true);
  });
  test('local file tasks do not require cloud login or network', () {
    expect(worker.blocked({'kind': 'local'}), 'waiting_system');
    worker.visible = true;
    expect(worker.blocked({'kind': 'local'}), isNull);
    expect(worker.owned({'kind': 'local'}), isTrue);
  });
  test('a cellular lease does not authorize a Wi-Fi-only file job', () {
    final row = {
      'kind': 'file',
      'file_source': {'connection_id': 'smb'},
      'file_target': {'local': true},
      'cellular': false,
    };
    worker
      ..connected = true
      ..wifi = true
      ..cellularLeased = true;
    expect(worker.blocked(row), 'waiting_system');
    expect(worker.blocked({...row, 'cellular': true}), isNull);
    worker.wifiLeased = true;
    expect(worker.blocked(row), isNull);
  });
  test(
    'failed destination export retains downloaded bytes and retries without cloud',
    () async {
      final file = File('${temp.path}/download.mp4');
      await file.writeAsString('verified payload');
      final row = <String, dynamic>{
        'id': 'download',
        'kind': 'download',
        'name': 'video.mp4',
        'status': 'queued',
        'download_path': file.path,
        'target_uri': 'content://target',
        'size': 16,
      };
      store.put(row);
      var fail = true;
      final keys = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            if (call.method == 'copyVideo') {
              keys.add((call.arguments as Map)['key'] as String);
              if (fail)
                throw PlatformException(code: 'permission', message: '重新授权');
              return {'uri': 'content://target/video', 'size': 16};
            }
            return null;
          });
      await worker.run(row, UploadCancellationToken());
      expect(store.get('download')!['status'], 'failed');
      expect(await file.readAsString(), 'verified payload');
      fail = false;
      store.put({...store.get('download')!, 'status': 'queued'});
      await worker.run(store.get('download')!, UploadCancellationToken());
      expect(store.get('download')!['status'], 'completed');
      expect(keys, ['download_0', 'download_0']);
    },
  );
  test(
    'local move completes only after the native verified copy returns',
    () async {
      final row = <String, dynamic>{
        'id': 'local',
        'kind': 'local',
        'uri': 'content://source',
        'target_uri': 'content://target',
        'name': 'v.mp4',
        'move': true,
        'size': 12,
        'status': 'queued',
      };
      store.put(row);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            expect(store.get('local')!['status'], 'copying');
            expect((call.arguments as Map)['move'], true);
            return {'uri': 'content://target/v', 'size': 12};
          });
      await worker.run(row, UploadCancellationToken());
      expect(store.get('local')!['status'], 'completed');
      expect(store.get('local')!['export_uri'], 'content://target/v');
    },
  );
}
