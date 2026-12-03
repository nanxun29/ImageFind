import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/transfer_feed.dart';
import 'package:imagefind_mobile/src/upload_api.dart';
import 'package:imagefind_mobile/src/upload_engine.dart';

import 'upload_test_support.dart';

class DeferredUploadApi extends FakeUploadApi {
  final response = Completer<UploadTaskRecord>();
  bool requested = false;
  @override
  Future<UploadTaskRecord> uploadTask(String id) {
    requested = true;
    return response.future;
  }
}

void main() {
  test(
    'disposed feed ignores pending local lookup and late device progress',
    () async {
      final ids = Completer<List<String>>();
      var deviceReads = 0;
      final controller = TransferFeedController(
        api: () => FakeUploadApi(),
        localIds: () => ids.future,
        deviceTasks: () {
          deviceReads++;
          return [];
        },
        onHandedOff: (_) {},
        observeLifecycle: false,
      );
      final refresh = controller.refresh();
      await Future<void>.delayed(Duration.zero);
      controller.dispose();
      ids.complete(['server']);
      await refresh;
      controller.onDeviceChanged([]);
      expect(deviceReads, 0);
    },
  );
  test(
    'disposed feed ignores pending server response without caching or repolling',
    () async {
      final api = DeferredUploadApi();
      var cached = 0;
      final controller = TransferFeedController(
        api: () => api,
        localIds: () async => ['server'],
        deviceTasks: () => [],
        onHandedOff: (_) {},
        cacheItem: (_) async {
          cached++;
        },
        observeLifecycle: false,
      );
      final refresh = controller.refresh();
      await waitFor(() => api.requested);
      await controller.refresh();
      controller.dispose();
      api.response.complete(
        UploadTaskRecord.fromJson({
          'id': 'server',
          'filename': 'server.mp4',
          'status': 'transferring',
          'size_bytes': 100,
        }),
      );
      await refresh;
      expect(cached, 0);
      await controller.refresh();
    },
  );
  test('terminal uploads do not retain an in-progress cloud-copy label', () {
    for (final status in ['completed', 'failed', 'cancelled', 'transferring']) {
      final row = mergeTransferRows(
        deviceRows: const [],
        localUploadIds: {'cloud'},
        serverStatusItems: const [],
        serverItems: [
          UploadTaskRecord.fromJson({
            'id': 'cloud',
            'status': status,
            'transfer_phase': 'external_copying',
            'size_bytes': 100,
            'transfer_done_bytes': 50,
          }),
        ],
      ).single;
      expect(row.byteProgressUnknown, status == 'transferring');
      if (status == 'completed') expect(row.bytesSent, 100);
    }
  });

  test(
    'scheduler failure retains the file and supports retry without reselecting',
    () {
      final row = mergeTransferRows(
        deviceRows: const [
          DeviceUploadTask(
            key: 'waiting',
            filename: 'vpn.mp4',
            sizeBytes: 32,
            bytesSent: 16,
            uploadId: 'existing-session',
            status: 'schedule_failed',
            canResume: true,
            error: '系统调度失败',
          ),
        ],
        serverItems: [],
        serverStatusItems: [],
      ).single;
      expect(row.failed, isTrue);
      expect(row.canRetry, isTrue);
      expect(row.canResume, isTrue);
      expect(row.requiresReselect, isFalse);
      expect(row.bytesSent, 16);
      expect(row.uploadId, 'existing-session');
    },
  );

  test('read failure remains actionable after merging with a server task', () {
    final row = mergeTransferRows(
      deviceRows: const [
        DeviceUploadTask(
          key: 'file',
          filename: '原始长文件名.mp4',
          sizeBytes: 4,
          bytesSent: 0,
          status: 'failed',
          error: '需要重新选择文件：权限已失效',
        ),
      ],
      serverItems: [],
      serverStatusItems: [],
    ).single;
    expect(row.requiresReselect, isTrue);
    expect(row.filename, '原始长文件名.mp4');
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  UploadTaskRecord serverTask({
    required String id,
    String status = 'receiving',
    String filename = 'movie.mp4',
    String title = '',
    double progress = 0.5,
    String stageLabel = '正在接收浏览器上传',
    String recoveryState = '',
    bool requiresReupload = false,
    bool canRetry = false,
    bool canCancel = false,
  }) => UploadTaskRecord.fromJson({
    'id': id,
    'status': status,
    'stage': status,
    'stage_label': stageLabel,
    'chunk_size': 4,
    'total_chunks': 3,
    'size_bytes': 12,
    'received_chunks': [0],
    'bytes_received': 4,
    'progress': progress,
    'filename': filename,
    'title': title,
    'recovery_state': recoveryState,
    'requires_reupload': requiresReupload,
    'can_retry': canRetry,
    'can_cancel': canCancel,
  });

  group('mergeTransferRows', () {
    test(
      'the local row stays authoritative while this device is uploading',
      () {
        final rows = mergeTransferRows(
          deviceRows: const [
            DeviceUploadTask(
              key: 'k1',
              uploadId: 'upload-1',
              filename: 'movie.mp4',
              sizeBytes: 12,
              bytesSent: 8,
              status: 'uploading',
              bytesPerSecond: 2048,
            ),
          ],
          serverItems: const [],
          serverStatusItems: [serverTask(id: 'upload-1')],
        );

        expect(rows.length, 1);
        expect(rows.single.key, 'device:k1');
        expect(rows.single.isDevice, isTrue);
        expect(rows.single.canPause, isTrue);
        expect(rows.single.canCancel, isTrue);
        expect(rows.single.bytesPerSecond, 2048);
      },
    );

    test('the hand-off marker gives way to the server task', () {
      final rows = mergeTransferRows(
        deviceRows: const [
          DeviceUploadTask(
            key: 'k1',
            uploadId: 'upload-1',
            filename: 'movie.mp4',
            sizeBytes: 12,
            bytesSent: 12,
            status: 'received',
          ),
        ],
        serverItems: const [],
        serverStatusItems: [
          serverTask(id: 'upload-1', status: 'transferring', progress: 0.4),
        ],
      );

      expect(rows.length, 1);
      expect(rows.single.key, 'server:upload-1');
      expect(rows.single.isDevice, isFalse);
      expect(rows.single.stageLabel, '正在接收浏览器上传');
    });

    test('a device row without a server task keeps its local progress', () {
      final rows = mergeTransferRows(
        deviceRows: const [
          DeviceUploadTask(
            key: 'k1',
            filename: 'movie.mp4',
            sizeBytes: 12,
            bytesSent: 6,
            status: 'uploading',
            bytesPerSecond: 1024,
          ),
        ],
        serverItems: const [],
        serverStatusItems: const [],
      );

      expect(rows.single.key, 'device:k1');
      expect(rows.single.isDevice, isTrue);
      expect(rows.single.progress, 0.5);
      expect(rows.single.deviceKey, 'k1');
      expect(rows.single.canPause, isTrue);
    });

    test('active rows rank above failures and history', () {
      final rows = mergeTransferRows(
        deviceRows: const [],
        localUploadIds: {'done', 'live', 'bad'},
        serverItems: [
          serverTask(id: 'done', status: 'completed', progress: 1),
          serverTask(id: 'live', status: 'transferring'),
        ],
        serverStatusItems: [
          serverTask(id: 'live', status: 'transferring'),
          serverTask(id: 'bad', status: 'failed', progress: 1),
        ],
      );

      expect(rows.map((row) => row.uploadId), ['live', 'bad', 'done']);
      expect(rows.first.active, isTrue);
      expect(rows[1].failed, isTrue);
      expect(rows.last.completed, isTrue);
    });

    test('a received device row is still in flight for ranking', () {
      final rows = mergeTransferRows(
        deviceRows: const [
          DeviceUploadTask(
            key: 'k1',
            uploadId: 'upload-2',
            filename: 'movie.mp4',
            sizeBytes: 12,
            bytesSent: 12,
            status: 'received',
          ),
        ],
        serverItems: [serverTask(id: 'done', status: 'completed', progress: 1)],
        serverStatusItems: const [],
      );

      expect(rows.map((row) => row.key), ['device:k1']);
      expect(rows.first.received, isTrue);
      expect(rows.first.stageLabel, contains('等待服务器转存'));
    });

    test('a failed server task exposes retry and re-upload affordances', () {
      final rows = mergeTransferRows(
        deviceRows: const [],
        localUploadIds: {'failed', 'lost'},
        serverItems: [
          serverTask(
            id: 'failed',
            status: 'failed',
            progress: 1,
            recoveryState: 'available',
            canRetry: true,
          ),
          serverTask(
            id: 'lost',
            status: 'failed',
            progress: 0.2,
            recoveryState: 'missing',
            requiresReupload: true,
          ),
        ],
        serverStatusItems: const [],
      );

      expect(rows.first.canRetry, isTrue);
      expect(rows.first.requiresReselect, isFalse);
      expect(rows[1].canRetry, isFalse);
      expect(rows[1].requiresReselect, isTrue);
    });
  });

  group('TransferFeedController', () {
    test('continuous local progress cannot postpone server refresh', () async {
      final api = FakeUploadApi();
      api.tasks['server'] = {
        'id': 'server',
        'status': 'transferring',
        'filename': 'server.mp4',
        'size_bytes': 100,
      };
      var tasks = <DeviceUploadTask>[];
      final controller = TransferFeedController(
        api: () => api,
        localIds: () async => api.tasks.keys.toList(),
        deviceTasks: () => tasks,
        onHandedOff: (_) {},
        observeLifecycle: false,
        activeInterval: const Duration(milliseconds: 30),
        idleInterval: const Duration(milliseconds: 30),
      );
      addTearDown(controller.dispose);
      await controller.refresh();
      api.tasks['server']!['status'] = 'completed';
      for (var i = 0; i < 20; i++) {
        tasks = [
          DeviceUploadTask(
            key: 'local',
            filename: 'local.mp4',
            sizeBytes: 100,
            bytesSent: i,
            status: 'uploading',
          ),
        ];
        controller.onDeviceChanged(tasks);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        controller.state.uploads
            .singleWhere((r) => r.uploadId == 'server')
            .status,
        'completed',
      );
    });

    test('polls while something is active and stops when nothing is', () async {
      final api = FakeUploadApi();
      api.tasks['upload-1'] = {
        'id': 'upload-1',
        'status': 'transferring',
        'stage': 'local_processing',
        'stage_label': '正在本地处理',
        'chunk_size': 4,
        'total_chunks': 3,
        'size_bytes': 12,
        'received_chunks': <int>[0, 1, 2],
        'bytes_received': 12,
        'progress': 1.0,
        'filename': 'movie.mp4',
        'source_id': 's1',
      };
      final controller = TransferFeedController(
        api: () => api,
        localIds: () async => api.tasks.keys.toList(),
        deviceTasks: () => const [],
        onHandedOff: (_) {},
        observeLifecycle: false,
        activeInterval: const Duration(milliseconds: 20),
        idleInterval: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      controller.start();
      await waitFor(
        () => controller.state.uploads.isNotEmpty,
        description: 'first page',
      );
      expect(controller.state.activeCount, 1);
      expect(controller.state.uploads.single.stageLabel, '正在本地处理');

      final before = api.tasks.length;
      expect(before, 1);

      // Once the task is finished the poll loop must go quiet.
      api.tasks['upload-1']!['status'] = 'completed';
      api.tasks['upload-1']!['stage'] = 'ai_queued';
      await waitFor(
        () => controller.state.uploads.single.status == 'completed',
        description: 'completion observed',
      );
      expect(controller.state.activeCount, 0);
    });

    test(
      'empty local history never lists or imports global server transfers',
      () async {
        final api = _FailingPageApi();
        final controller = TransferFeedController(
          api: () => api,
          deviceTasks: () => const [],
          onHandedOff: (_) {},
          observeLifecycle: false,
        );
        addTearDown(controller.dispose);
        await controller.refresh();
        expect(controller.state.uploads, isEmpty);
        expect(controller.state.error, isNull);
        expect(controller.state.loading, false);
      },
    );

    test(
      'cached local metadata survives offline refresh without importing other clients',
      () async {
        final api = _OfflineStatusApi();
        final controller = TransferFeedController(
          api: () => api,
          deviceTasks: () => [],
          onHandedOff: (_) {},
          observeLifecycle: false,
          localIds: () async => ['mine'],
          cachedItems: () async => [
            {
              'id': 'mine',
              'filename': 'mine.mp4',
              'status': 'transferring',
              'size_bytes': 12,
            },
            {
              'id': 'other',
              'filename': 'other.mp4',
              'status': 'completed',
              'size_bytes': 20,
            },
          ],
        );
        addTearDown(controller.dispose);
        await controller.refresh();
        expect(controller.state.uploads.map((r) => r.uploadId), ['mine']);
        expect(api.requested, ['mine']);
      },
    );

    test(
      'a hand-off marker is acknowledged once the server reports it',
      () async {
        final api = FakeUploadApi();
        api.tasks['upload-1'] = {
          'id': 'upload-1',
          'status': 'receiving',
          'chunk_size': 4,
          'total_chunks': 3,
          'size_bytes': 12,
          'received_chunks': <int>[0],
          'bytes_received': 4,
          'progress': 0.3,
          'filename': 'movie.mp4',
          'source_id': 's1',
        };
        final acknowledged = <String>[];
        final controller = TransferFeedController(
          api: () => api,
          deviceTasks: () => const [
            DeviceUploadTask(
              key: 'k1',
              uploadId: 'upload-1',
              filename: 'movie.mp4',
              sizeBytes: 12,
              bytesSent: 12,
              status: 'received',
            ),
          ],
          onHandedOff: acknowledged.add,
          observeLifecycle: false,
        );
        addTearDown(controller.dispose);

        controller.start();
        await waitFor(
          () => acknowledged.isNotEmpty,
          description: 'hand-off acknowledged',
        );
        expect(acknowledged, ['upload-1']);
        expect(controller.state.uploads.single.isDevice, isFalse);
      },
    );

    test('the engine error is reported alongside the task list', () async {
      final api = FakeUploadApi();
      final controller = TransferFeedController(
        api: () => api,
        localIds: () async => api.tasks.keys.toList(),
        deviceTasks: () => const [],
        onHandedOff: (_) {},
        engineError: () => '队列损坏',
        observeLifecycle: false,
      );
      addTearDown(controller.dispose);

      controller.start();
      await waitFor(
        () => controller.state.engineError != null,
        description: 'engine error surfaced',
      );
      expect(controller.state.engineError, '队列损坏');
    });
  });
}

/// Always fails the page request.
class _FailingPageApi extends FakeUploadApi {
  @override
  Future<UploadPage> uploadPage({int page = 1, int pageSize = 20}) async {
    throw const ApiException('服务器不可用');
  }
}

class _OfflineStatusApi extends FakeUploadApi {
  final requested = <String>[];
  @override
  Future<UploadTaskRecord> uploadTask(String id) async {
    requested.add(id);
    throw const ApiException('离线');
  }
}
