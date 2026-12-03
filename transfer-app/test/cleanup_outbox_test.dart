import 'dart:async' show Completer, TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/cloud139.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/upload_api.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'file_worker_test.dart' show MemoryFiles;

class CleanupCloud extends Cloud139 {
  CleanupCloud() : super('');
  final trashed = <String>[];
  bool moved = false;
  void Function()? onLookup;
  @override
  Future<Map<String, dynamic>?> child(String parent, String name) async {
    onLookup?.call();
    if (parent == 'root') return {'fileId': 'staging'};
    return moved ? null : {'fileId': 'temporary'};
  }

  @override
  Future<void> trash(String id) async {
    trashed.add(id);
  }

  @override
  void close() {}
}

class CleanupTestWorker extends TransferWorker {
  CleanupTestWorker(super.store);
  final provider = CleanupCloud();
  @override
  Future<Cloud139> cloud(Map<String, dynamic> row) async => provider;
}

class CleanupFiles extends MemoryFiles {
  @override
  Future<Map<String, dynamic>?> stat(String path) async {
    final value = await super.stat(path);
    return value == null ? null : {...value, 'name': path.split('/').last};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late QueueStore store;
  late CleanupTestWorker worker;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cleanup-outbox-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    messenger.setMockMethodCallHandler(workerChannel, (_) async => null);
    store = QueueStore(sqlite3.openInMemory());
    worker = CleanupTestWorker(store)
      ..visible = true
      ..connected = true
      ..wifi = true
      ..cloudAccount = 'cloud';
    worker.api.root = 'https://library.example';
    worker.api.session = {'device_id': 'device'};
    worker.config = {
      'binding_id': 'binding',
      'source_id': 'source',
      'cloud_root_id': 'root',
    };
  });
  tearDown(() async {
    store.close();
    await temp.delete(recursive: true);
  });
  Map<String, dynamic> upload({bool promoted = false}) => {
    'id': 'task',
    'kind': 'upload',
    'status': 'failed',
    'server': 'https://library.example',
    'system_device_id': 'device',
    'cloud_account': 'cloud',
    'cloud_root_id': 'root',
    'binding_id': 'binding',
    'source_id': 'source',
    'registration_id': 'reservation',
    'physical_key': 'folder/ciphertext',
    'cloud_session': {
      'fileId': 'temporary',
      'uploadUrl': 'https://secret/?token=secret',
      'authorization': 'secret',
    },
    'password': 'secret',
    'crypt_key': 'secret',
    'cipher_sha': 'a' * 64,
    'promoted': promoted,
  };

  test(
    'offline removal is immediate; manifest contains only identifiers and proofs',
    () async {
      worker.connected = false;
      final row = upload();
      store.put(row);
      final result = await worker.handle('command', {
        'action': 'clearHistory',
        'keys': ['task'],
      });
      expect(result, {'cleared': 1, 'pending': 0});
      expect(store.get('task'), isNull);
      expect(worker.provider.trashed, isEmpty);
      final job = store.cleanupJobs().single;
      expect(job['ready'], true);
      expect(jsonEncode(job), isNot(contains('secret')));
      expect(jsonEncode(job), isNot(contains('cloud_session')));
      expect((job['steps'] as List).map((s) => s['kind']), [
        'cloud_temp',
        'reservation',
      ]);
    },
  );

  test(
    'completed file history does not open its disconnected provider',
    () async {
      var opened = 0;
      worker.cleanupProvider = (_) async {
        opened++;
        throw StateError('offline');
      };
      final row = {
        'id': 'file',
        'kind': 'file',
        'status': 'completed',
        'file_target': {
          'connection_id': 'deleted',
          'connection_identity': 'a' * 64,
        },
        'file_plan': [
          {'committed': true, 'temporary': '/.imagefind-file-0.part'},
        ],
      };
      store.put(row);
      await worker.deleteTask(row);
      await worker.processCleanup();
      expect(opened, 0);
      expect(store.cleanupJobs(), isEmpty);
    },
  );

  test(
    'promoted, deduplicated and registered files never produce trash steps',
    () {
      for (final row in [
        upload(promoted: true),
        {...upload(), 'status': 'deduplicated'},
        {...upload(), 'status': 'registered'},
        {...upload(), 'move_pending': true},
      ]) {
        final steps = worker.cleanupManifest(row)['steps'] as List;
        expect(steps.where((s) => s['kind'] == 'cloud_temp'), isEmpty);
        expect(steps.where((s) => s['kind'] == 'reservation'), isEmpty);
      }
    },
  );

  test(
    'remote checkpoint survives reopen, retry skips already successful step and sanitizes errors',
    () async {
      final disk = QueueStore(sqlite3.open('${temp.path}/queue.sqlite'));
      disk.putCleanup({...worker.cleanupManifest(upload()), 'ready': true});
      disk.close();
      final reopened = QueueStore(sqlite3.open('${temp.path}/queue.sqlite'));
      final other = TransferWorker(reopened)
        ..visible = true
        ..connected = true
        ..wifi = true;
      final calls = <String>[];
      other.cleanupExecutor = (_, step) async {
        calls.add('${step['kind']}');
        if (step['kind'] == 'reservation')
          throw StateError('token=secret https://signed-url');
      };
      await other.processCleanup();
      expect(reopened.cleanupJobs().single['next'], 1);
      await other.processCleanup();
      expect(calls, ['cloud_temp', 'reservation']);
      expect(jsonEncode(reopened.cleanupJobs()), isNot(contains('secret')));
      final failed = reopened.cleanupJobs().single;
      expect(failed['error_code'], 'provider');
      expect(
        failed['retry_at'],
        greaterThan(DateTime.now().millisecondsSinceEpoch),
      );
      failed['retry_at'] = 0;
      reopened.putCleanup(failed);
      other.cleanupExecutor = (_, step) async {
        calls.add('${step['kind']}');
      };
      await other.processCleanup();
      expect(calls, ['cloud_temp', 'reservation', 'reservation']);
      expect(reopened.cleanupJobs(), isEmpty);
      reopened.close();
    },
  );

  test(
    'GC respects visibility, connectivity and Wi-Fi-only preference',
    () async {
      store.putCleanup({...worker.cleanupManifest(upload()), 'ready': true});
      var calls = 0;
      worker.cleanupExecutor = (_, _) async {
        calls++;
      };
      worker.visible = false;
      await worker.processCleanup();
      worker.visible = true;
      worker.connected = false;
      await worker.processCleanup();
      worker.connected = true;
      worker.wifi = false;
      await worker.processCleanup();
      expect(calls, 0);
      worker.wifi = true;
      await worker.processCleanup();
      expect(calls, 1);
      expect(worker.maintenanceActive, false);
    },
  );

  test(
    'account/server/device mismatches perform zero cloud deletion calls',
    () async {
      for (final scope in [
        {'cloud_account': 'different'},
        {'server': 'https://other.example'},
        {'system_device_id': 'other-device'},
        {'system_device_id': null},
      ]) {
        final job = worker.cleanupManifest({...upload(), ...scope});
        final step = Map<String, dynamic>.from(
          (job['steps'] as List).first as Map,
        );
        await expectLater(
          worker.executeCleanupStep(job, step),
          throwsA(isA<CleanupBlocked>()),
        );
      }
      expect(worker.provider.trashed, isEmpty);
    },
  );

  test(
    'cloud GC only trashes exact object still in its original staging folder',
    () async {
      final job = worker.cleanupManifest(upload());
      final step = Map<String, dynamic>.from(
        (job['steps'] as List).first as Map,
      );
      worker.provider.moved = true;
      await worker.executeCleanupStep(job, step);
      expect(worker.provider.trashed, isEmpty);
      worker.provider.moved = false;
      await worker.executeCleanupStep(job, step);
      expect(worker.provider.trashed, ['temporary']);
    },
  );

  test(
    'account or visibility change during remote lookup prevents deletion',
    () async {
      final job = worker.cleanupManifest(upload());
      final step = Map<String, dynamic>.from(
        (job['steps'] as List).first as Map,
      );
      worker.provider.onLookup = () => worker.cloudAccount = 'new-account';
      await expectLater(
        worker.executeCleanupStep(job, step),
        throwsA(isA<CleanupBlocked>()),
      );
      expect(worker.provider.trashed, isEmpty);
      worker.cloudAccount = 'cloud';
      worker.provider.onLookup = () => worker.visible = false;
      await expectLater(
        worker.executeCleanupStep(job, step),
        throwsA(isA<CleanupBlocked>()),
      );
      expect(worker.provider.trashed, isEmpty);
    },
  );

  test(
    'shutdown cancels maintenance and waits for the actual operation before closing storage',
    () async {
      final isolated = QueueStore(sqlite3.openInMemory());
      final other = TransferWorker(isolated)
        ..visible = true
        ..connected = true
        ..wifi = true;
      isolated.putCleanup({...worker.cleanupManifest(upload()), 'ready': true});
      final entered = Completer<void>(), operation = Completer<void>();
      other.cleanupExecutor = (_, _) {
        other.cancelMaintenance = () =>
            operation.completeError(TimeoutException('cancelled'));
        entered.complete();
        return operation.future;
      };
      final work = other.processCleanup();
      await entered.future;
      await other.handle('shutdown', {});
      await work;
      expect(other.maintenanceActive, isFalse);
      expect(other.closed, isTrue);
    },
  );

  test(
    'active removal persists stop intent then waits for final callback without resurrection',
    () async {
      final row = upload()..['status'] = 'uploading';
      store.put(row);
      final token = UploadCancellationToken();
      worker.running['task'] = token;
      final deletion = worker.deleteTask(row);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(token.isCancelled, true);
      expect(store.get('task')!['status'], 'deleting');
      worker.save({
        ...row,
        'cloud_session': {'fileId': 'last-file'},
      }, status: 'failed');
      worker.running.remove('task');
      await deletion;
      expect(store.get('task'), isNull);
      worker.save(row, status: 'completed');
      expect(store.get('task'), isNull);
      expect(jsonEncode(store.cleanupJobs()), contains('last-file'));
    },
  );

  test(
    'legacy hidden/deleting/cleanup_pending migrate without networking',
    () async {
      store.put({
        ...upload(),
        'status': 'deleting',
        'status_before_delete': 'failed',
      });
      store.put({
        'id': 'hidden',
        'kind': 'local',
        'status': 'completed',
        'history_hidden': true,
      });
      store.put({
        ...upload(),
        'id': 'cancelled',
        'status': 'cancelled',
        'cleanup_pending': true,
      });
      await worker.migrateCleanup();
      expect(store.get('task'), isNull);
      expect(store.get('hidden'), isNull);
      expect(store.get('cancelled')!['cleanup_enqueued'], true);
      expect(store.get('cancelled')!.containsKey('cleanup_pending'), false);
      expect(worker.provider.trashed, isEmpty);
    },
  );

  test(
    'retained download survives restart after rename before row removal',
    () async {
      final dir = await store.directory('download');
      final retained = Directory('${temp.path}/downloads');
      await retained.create();
      await File(
        '${retained.path}/download-movie.mp4',
      ).writeAsString('finished');
      final row = {
        'id': 'download',
        'kind': 'download',
        'status': 'deleting',
        'name': 'movie.mp4',
        'download_path': '${dir.path}/movie.mp4',
        'retained_download_path': '${retained.path}/download-movie.mp4',
      };
      store.put(row);
      await worker.migrateCleanup();
      expect(
        await File('${retained.path}/download-movie.mp4').readAsString(),
        'finished',
      );
      expect(store.get('download'), isNull);
    },
  );

  test(
    'GC refuses changed temp content and preserves committed targets',
    () async {
      final files = CleanupFiles();
      final path = '/.imagefind-task-0.part';
      files.files[path] = [1, 2, 3];
      worker.cleanupProvider = (_) async => files;
      final row = {
        'id': 'task',
        'kind': 'file',
        'status': 'failed',
        'file_target': {
          'connection_id': 'connection',
          'connection_identity': 'a' * 64,
        },
        'file_plan': [
          {
            'temporary': path,
            'actual_size': 3,
            'sha256': sha256.convert([9, 9, 9]).toString(),
          },
        ],
      };
      final job = worker.cleanupManifest(row);
      final step = Map<String, dynamic>.from(
        (job['steps'] as List).first as Map,
      );
      await expectLater(
        worker.executeCleanupStep(job, step),
        throwsA(isA<CleanupBlocked>()),
      );
      expect(files.files[path], [1, 2, 3]);
      step['sha256'] = sha256.convert([1, 2, 3]).toString();
      await worker.executeCleanupStep(job, step);
      expect(files.files.containsKey(path), false);
    },
  );
}
