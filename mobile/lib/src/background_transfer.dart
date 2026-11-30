import 'dart:async';
import 'update_coalescing.dart';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'offline_database.dart';
import 'transfer_host.dart';
import 'transfer_services.dart';
import 'transfer_progress.dart';
import 'upload_engine.dart';

const _workerChannel = MethodChannel('imagefind/transfer_worker');

/// Called only by the native singleton host, never by a page or a widget.
Future<void> runBackgroundTransfers() async {
  WidgetsFlutterBinding.ensureInitialized();
  final worker = BackgroundTransfers();
  _workerChannel.setMethodCallHandler(
    (call) => worker.handle(
      call.method,
      Map<String, dynamic>.from(call.arguments as Map? ?? {}),
    ),
  );
  await worker.initialize();
  final capabilities = await _workerChannel.invokeMapMethod<String, dynamic>(
    'ready',
  );
  worker.uidt = (capabilities?['sdk'] as int? ?? 0) >= 34;
}

class BackgroundTransfers {
  final database = OfflineDatabase();
  final api = ImageFindApi(const FlutterSecureStorage());
  final permits = TransferPermits();
  bool uidt = true;
  int _networkEpoch = 0;
  int _acknowledgedNetworkEpoch = 0;
  late final DeviceUploadController uploads;
  late final OfflineDownloadController downloads;
  final Set<String> _downloadRuns = {};
  bool _wifiLeased = false, _cellularLeased = false;
  bool _wifi = false, _connected = false;
  final Map<String, int> _payloadBytes = {};

  void _recordPayload(bool cellular, String direction, int bytes) {
    final key = '${cellular ? 'cellular' : 'wifi'}${direction}Transferred';
    _payloadBytes.update(key, (value) => value + bytes, ifAbsent: () => bytes);
  }

  bool _thermalPause = false;
  bool _authenticated = false, _closed = false, _engineAuthenticated = false;
  Map<String, dynamic> _scheduleReasons = const {};
  Timer? _tick, _progress;
  void Function()? _stopUploadUpdates;
  StreamSubscription<List<OfflineEntry>>? _downloadUpdates;
  Object? _uploadStates, _downloadStates;
  Future<void> _serial = Future.value();

  Future<void> initialize() async {
    var restored = false;
    try {
      restored = await api.restore();
      _authenticated = restored && await api.verifySession();
    } catch (_) {
      // A temporary verification failure must not discard a recovered session.
      // Transfer requests still stop on an explicit server 401/403 response.
      _authenticated = restored;
    }
    uploads = DeviceUploadController(
      api,
      database,
      observeLifecycle: false,
      wakeLock: (_) async {},
      acquirePermit: permits.acquire,
      onPayloadBytes: (cellular, bytes) =>
          _recordPayload(cellular, 'Upload', bytes),
    );
    uploads.eligibleKeys = {};
    downloads = OfflineDownloadController(
      api,
      database,
      acquirePermit: permits.acquire,
      onPayloadBytes: (cellular, bytes) =>
          _recordPayload(cellular, 'Download', bytes),
    );
    // A process can disappear at any instruction. Only durable user pauses
    // stay paused; an interrupted writer is safe to reconcile and claim again.
    for (final row in await database.uploadQueue()) {
      if (_transient(row.status))
        await _uploadStatus(row.key, 'system_interrupted');
    }
    for (final row in await database.watchDownloads().first) {
      if (row.status == 'downloading') {
        await database.setDownloadStatus(row.videoId, 'system_interrupted');
      }
    }
    _stopUploadUpdates = uploads.addListener((tasks) {
      final states = [
        for (final task in tasks) [task.key, task.status, task.error],
      ];
      if (sameSnapshot(states, _uploadStates)) return;
      _uploadStates = states;
      unawaited(_publish(force: true));
    }, fireImmediately: false);
    _downloadUpdates = database.watchDownloads().listen((rows) {
      final states = [
        for (final row in rows) [row.videoId, row.status, row.error],
      ];
      if (sameSnapshot(states, _downloadStates)) return;
      _downloadStates = states;
      unawaited(_publish(force: true));
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_thermalPause) unawaited(_enqueue(_reconcile));
    });
    _progress = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!_closed && !_thermalPause) unawaited(_publish());
    });
  }

  Future<void> _enqueue(Future<void> Function() work) {
    final operation = _serial.then((_) => work());
    _serial = operation.catchError((Object error, StackTrace stack) {
      debugPrint('[imagefind background] $error\n$stack');
    });
    return operation;
  }

  Future<dynamic> handle(String method, Map<String, dynamic> args) =>
      _enqueue(() async {
        if (method == 'shutdown') {
          _closed = true;
          _tick?.cancel();
          _progress?.cancel();
          _stopUploadUpdates?.call();
          await _downloadUpdates?.cancel();
          await _stopRunning('system_interrupted');
          uploads.dispose();
          downloads.dispose();
          if (_publishing) await _publishDone!.future;
          await database.close();
          return;
        }
        if (method == 'bind') {
          uploads.eligibleKeys = {};
          await _stopRunning('login_required');
          uploads.onSessionLost();
          _engineAuthenticated = false;
          api.useTransferSession(args);
          _authenticated = args['cookie'] != null;
        } else if (method == 'network') {
          _networkEpoch = (args['epoch'] as num?)?.toInt() ?? 0;
          _wifiLeased = args['wifiLeased'] == true;
          _cellularLeased = args['cellularLeased'] == true;
          _wifi = args['wifi'] == true;
          _connected = args['connected'] == true;
          final budget = (args['transferBudget'] as num?)?.toInt() ?? 2;
          _thermalPause = budget == 0;
          permits.setLimit(budget);
          if (budget == 1 && permits.active > 1) {
            uploads.eligibleKeys = {};
            await _stopRunning('waiting_system');
          }
          _scheduleReasons = Map<String, dynamic>.from(
            args['reasons'] as Map? ?? {},
          );
        } else if (method == 'command') {
          await _command(args);
        }
        await _reconcile(
          forceSummary: method == 'network' ||
              (method == 'command' && args['action'] == 'refresh'),
        );
      });

  Future<void> _command(Map<String, dynamic> args) async {
    final action = '${args['action']}';
    final kind = '${args['kind']}';
    final key = '${args['key']}';
    if (action == 'sessionLost') {
      _authenticated = false;
      uploads.eligibleKeys = {};
      await _stopRunning('login_required');
      uploads.onSessionLost();
      _engineAuthenticated = false;
      return;
    }
    if (action == 'pauseAll' || action == 'cancelAll') {
      uploads.eligibleKeys = {};
      final uploadRows = await database.uploadQueue();
      final downloadRows = await database.watchDownloads().first;
      for (final row in uploadRows) {
        if (_pending(row.status))
          await _command({
            'action': action == 'pauseAll' ? 'pause' : 'cancel',
            'kind': 'upload',
            'key': row.key,
          });
      }
      for (final row in downloadRows) {
        if (_pending(row.status))
          await _command({
            'action': action == 'pauseAll' ? 'pause' : 'cancel',
            'kind': 'download',
            'key': row.videoId,
          });
      }
      return;
    }
    final context = await database.transferContext(kind, key);
    // Old server tasks may be paused/deleted locally, but must NEVER make a
    // request with the new server's cookie or identifiers.
    final owner = context == null || context['server'] == api.serverRoot;
    if (action == 'clearServerHistory') {
      final uploadId = '${args['uploadId']}';
      for (final task
          in uploads.tasks
              .where(
                (task) =>
                    task.uploadId == uploadId &&
                    (task.received ||
                        {
                          'failed',
                          'cancelled',
                          'completed',
                        }.contains(task.status)),
              )
              .toList()) {
        await uploads.clearHistory(task.key);
      }
      await database.clearLinkedUploadHistory(uploadId, server: api.serverRoot);
      return;
    }
    if (action == 'clearHistory') {
      if (kind == 'download') {
        await downloads.clearHistory(key);
      } else {
        await uploads.clearHistory(key);
      }
      return;
    }
    if (action == 'allowCellular') {
      await database.updateTransfer(
        kind,
        key,
        cellular: args['allowed'] == true,
      );
      return;
    }
    if (action == 'pause') {
      if (kind == 'upload')
        await uploads.pauseAndWait(key);
      else
        await downloads.pause(key);
      await database.updateTransfer(kind, key, interruption: 'user_paused');
    } else if (action == 'cancel' || action == 'delete') {
      if (kind == 'upload') {
        await uploads.cancel(key, discard: owner && args['discard'] != false);
      } else if (action == 'delete') {
        await downloads.remove(key);
      } else {
        await downloads.cancel(key);
      }
    } else if (action == 'resume') {
      if (!owner) throw const ApiException('请连接任务所属服务器后继续。');
      await database.updateTransfer(kind, key);
      if (kind == 'upload')
        await _uploadStatus(key, 'queued');
      else {
        await database.hideDownloadHistory(key, hidden: false);
        await database.setDownloadStatus(key, 'queued');
      }
    }
  }

  Future<String?> _blocked(String kind, String key) async {
    var context = await database.transferContext(kind, key);
    if (context == null && api.serverRoot != null && _authenticated) {
      // One-time migration of queues created before server ownership existed.
      await database.bindTransfer(kind, key, api.serverRoot!);
      context = await database.transferContext(kind, key);
    }
    final cellular = context?['cellular'] == 1;
    final schedulerId = uidt
        ? 'uidt:${cellular ? 4817 : 4816}'
        : 'work:transfer_${cellular ? 'cellular' : 'wifi'}';
    if (context != null && context['scheduler_id'] != schedulerId) {
      await database.updateTransfer(kind, key, schedulerId: schedulerId);
    }
    final reason = transferBlockingReason(
      authenticated:
          _authenticated &&
          context?['server'] == api.serverRoot &&
          context?['account'] == 'admin',
      connected: _connected,
      wifi: _wifi,
      cellular: context?['cellular'] == 1,
      leased: cellular ? _cellularLeased : _wifiLeased,
      schedulerReason:
          '${_scheduleReasons[context?['cellular'] == 1 ? 'cellular' : 'wifi'] ?? 'waiting_system'}',
    );
    if (_thermalPause && (reason == null || reason == 'waiting_system')) {
      return 'waiting_thermal';
    }
    return reason;
  }

  Future<void> _stopRunning(String reason) async {
    for (final key in uploads.runningKeys.toList()) {
      if (!uploads.runningKeys.contains(key)) continue;
      await uploads.pauseAndWait(key);
      final current = await database.uploadFor(key);
      if (current?.status != 'paused') continue;
      await _uploadStatus(key, reason);
      await database.updateTransfer('upload', key, interruption: reason);
    }
    for (final key in _downloadRuns.toList()) {
      if (!_downloadRuns.contains(key)) continue;
      await downloads.pause(key);
      final current = await database.downloadFor(key);
      if (current?.status != 'paused') continue;
      await database.setDownloadStatus(key, reason, error: _message(reason));
      await database.updateTransfer('download', key, interruption: reason);
    }
  }

  Future<void> _reconcile({bool forceSummary = false}) async {
    if (_closed) return;
    if (_engineAuthenticated && !uploads.isAuthenticated) {
      _authenticated = false;
      _engineAuthenticated = false;
      uploads.eligibleKeys = {};
    }
    final allowed = <String>{};
    final rows = await database.uploadQueue();
    // Block new claims BEFORE cancelling an in-flight request.
    uploads.eligibleKeys = allowed;
    for (final row in rows) {
      if (!_pending(row.status)) continue;
      final reason = await _blocked('upload', row.key);
      if (reason != null) {
        if (uploads.runningKeys.contains(row.key)) {
          await uploads.pauseAndWait(row.key);
          final current = await database.uploadFor(row.key);
          if (current == null ||
              (!_pending(current.status) && current.status != 'paused')) {
            continue;
          }
        }
        if (row.status != reason) {
          await _uploadStatus(row.key, reason);
          await database.updateTransfer(
            'upload',
            row.key,
            interruption: reason,
          );
        }
      } else {
        allowed.add(row.key);
        if (_waiting(row.status)) await _uploadStatus(row.key, 'queued');
      }
    }
    if (allowed.isNotEmpty) {
      await uploads.refresh();
      if (!_engineAuthenticated) {
        _engineAuthenticated = true;
        uploads.onAuthenticated();
      } else {
        uploads.dispatch();
      }
    }
    final downloadRows = await database.watchDownloads().first;
    for (final row in downloadRows) {
      if (!_pending(row.status)) continue;
      final reason = await _blocked('download', row.videoId);
      if (reason != null) {
        if (_downloadRuns.contains(row.videoId)) {
          await downloads.pause(row.videoId);
          final current = await database.downloadFor(row.videoId);
          if (current == null ||
              (!_pending(current.status) && current.status != 'paused')) {
            continue;
          }
        }
        if (row.status != reason) {
          await database.setDownloadStatus(
            row.videoId,
            reason,
            error: _message(reason),
          );
          await database.updateTransfer(
            'download',
            row.videoId,
            interruption: reason,
          );
        }
      } else if (!_downloadRuns.contains(row.videoId) &&
          _downloadRuns.length < 2) {
        final context = await database.transferContext('download', row.videoId);
        final payload = jsonDecode('${context?['payload'] ?? '{}'}') as Map;
        if (payload['video'] is! Map) {
          await database.setDownloadStatus(
            row.videoId,
            'paused',
            error: '旧版下载任务，请点击继续以核对源文件',
          );
          continue;
        }
        _downloadRuns.add(row.videoId);
        unawaited(_download(row.videoId, payload));
      }
    }
    await uploads.refresh();
    _acknowledgedNetworkEpoch = _networkEpoch;
    await _publish(force: forceSummary);
  }

  Future<void> _download(String id, Map payload) async {
    try {
      // Refresh metadata/direct URL on every claim; signed URLs and keys never
      // live in the task database. Source validation happens before append.
      final video = await api.video(id);
      final row = await database.downloadFor(id);
      if (row == null ||
          row.status == 'paused' ||
          row.status == 'cancelled' ||
          await _blocked('download', id) != null)
        return;
      await downloads.download(video, proxy: payload['proxy'] == true);
    } catch (error) {
      final row = await database.downloadFor(id);
      if (row != null &&
          !_waiting(row.status) &&
          row.status != 'paused' &&
          row.status != 'cancelled' &&
          row.status != 'completed') {
        final auth =
            error is ApiException && {401, 403}.contains(error.statusCode);
        if (auth) {
          _authenticated = false;
          _engineAuthenticated = false;
          uploads.eligibleKeys = {};
          uploads.onSessionLost();
        }
        // A socket can fail just before the connectivity callback cancels it.
        // Preserve automatic network recovery instead of racing into "failed".
        final blocked = auth
            ? 'login_required'
            : await _blocked('download', id);
        await database.setDownloadStatus(
          id,
          blocked ?? 'failed',
          error: blocked != null
              ? _message(blocked)
              : error is ApiException
              ? error.message
              : '$error',
        );
        if (blocked != null)
          await database.updateTransfer('download', id, interruption: blocked);
      }
    } finally {
      _downloadRuns.remove(id);
    }
  }

  Future<void> _uploadStatus(String key, String status) async {
    await (database.update(
      database.uploadEntries,
    )..where((row) => row.key.equals(key))).write(
      UploadEntriesCompanion(
        status: Value(status),
        error: Value(_message(status)),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  static String? _message(String status) => switch (status) {
    'waiting_wifi' => '等待 Wi-Fi，可为本任务放行移动数据',
    'offline' => '等待联网',
    'login_required' => '请连接任务所属服务器并登录',
    'system_interrupted' => '系统中断，已保留进度',
    'waiting_system' => '等待系统调度',
    'waiting_thermal' => '设备温度较高，降温后继续',
    'schedule_failed' => '系统调度失败，请查看详情后重试',
    _ => null,
  };
  static bool _transient(String s) => const {
    'preparing',
    'hashing',
    'creating',
    'checking-session',
    'uploading',
    'verifying',
  }.contains(s);
  static bool _waiting(String s) => const {
    'offline',
    'waiting_wifi',
    'system_interrupted',
    'waiting_system',
    'waiting_thermal',
    'schedule_failed',
    'login_required',
  }.contains(s);
  static bool _pending(String s) =>
      s == 'queued' || _transient(s) || _waiting(s) || s == 'downloading';

  Object? _lastPublished;
  DateTime? _lastProgressPublish;
  bool _publishing = false;
  Completer<void>? _publishDone;
  Map<String, Object> _summary = {};
  List<Map<String, dynamic>> _uploadBatch = [], _downloadBatch = [];
  DateTime _lastSummary = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _publish({bool force = false}) async {
    if (_closed) return;
    if (_publishing) {
      if (force) {
        await _publishDone!.future;
        await _publish(force: true);
      }
      return;
    }
    _publishing = true;
    final published = _publishDone = Completer<void>();
    try {
      final now = DateTime.now();
      if (force || now.difference(_lastSummary) >= const Duration(seconds: 1)) {
        _lastSummary = now;
        var wifiPending = 0, cellularPending = 0, total = 0, done = 0;
        var runnable = 0;
        final remaining = <String, int>{
          for (final policy in ['wifi', 'cellular'])
            for (final direction in ['Upload', 'Download'])
              '$policy${direction}Remaining': 0,
        };
        final uploadRows = await database.uploadQueue();
        final hidden = await database.watchHiddenDownloadHistory().first;
        final downloadRows = (await database.watchDownloads().first).where(
          (row) => !hidden.contains(row.videoId),
        );
        final batchItems = <String, List<Map<String, dynamic>>>{
          'upload': [],
          'download': [],
        };
        for (final item in [
          for (final row in uploadRows)
            ('upload', row.key, row.status, row.sizeBytes, row.bytesSent),
          for (final row in downloadRows)
            (
              'download',
              row.videoId,
              row.status,
              row.totalBytes ?? 0,
              row.bytesDownloaded,
            ),
        ]) {
          final context = await database.transferContext(item.$1, item.$2);
          if (!_authenticated || context?['server'] != api.serverRoot) continue;
          batchItems[item.$1]!.add({
            'task_key': item.$2,
            'status': item.$3,
            'size': item.$4,
            'done': item.$5,
          });
          if (!_pending(item.$3)) continue;
          if (context?['cellular'] == 1)
            cellularPending++;
          else
            wifiPending++;
          final policy = context?['cellular'] == 1 ? 'cellular' : 'wifi';
          final direction = item.$1 == 'upload' ? 'Upload' : 'Download';
          final estimate = '$policy${direction}Remaining';
          if (item.$4 <= 0) {
            remaining[estimate] = -1;
          } else if (remaining[estimate] != -1) {
            remaining[estimate] = remaining[estimate]! +
                (item.$4 - item.$5).clamp(0, item.$4).toInt();
          }
          total += item.$4;
          done += item.$5;
          if (await _blocked(item.$1, item.$2) == null) runnable++;
        }
        if (api.serverRoot != null) {
          await database.syncProgressBatch(
            api.serverRoot!,
            'upload',
            batchItems['upload']!,
          );
          await database.syncProgressBatch(
            api.serverRoot!,
            'download',
            batchItems['download']!,
          );
          _uploadBatch = await database.progressBatch(
            api.serverRoot!,
            'upload',
          );
          _downloadBatch = await database.progressBatch(
            api.serverRoot!,
            'download',
          );
        }
        _summary = {
          ...remaining,
          'runnable': runnable,
          'wifiPending': wifiPending,
          'cellularPending': cellularPending,
          'totalBytes': total,
          'doneBytes': done,
        };
      }
      final snapshot = <String, dynamic>{
        ..._payloadBytes,
        'networkEpoch': _acknowledgedNetworkEpoch,
        'uploads': [
          for (final task in uploads.tasks)
            {
              'key': task.key,
              'filename': task.filename,
              'sizeBytes': task.sizeBytes,
              'bytesSent': task.bytesSent,
              'status': task.status,
              'uploadId': task.uploadId,
              'sourcePath': task.sourcePath,
              'localPath': task.localPath,
              'error': task.error,
              'bytesPerSecond': task.bytesPerSecond,
              'canResume': task.canResume,
              'deduplicated': task.deduplicated,
              'videoId': task.videoId,
            },
        ],
        'downloads': downloads.activeTasks.toList(),
        'uploadProgress': summarizeTransfers(
          _uploadBatch,
          live: {
            for (final task in uploads.tasks)
              task.key: {
                'size': task.sizeBytes,
                'done': task.bytesSent,
                'status': task.status,
                'bytesPerSecond': task.bytesPerSecond,
              },
          },
        ),
        'downloadProgress': summarizeTransfers(
          _downloadBatch,
          live: downloads.liveProgress,
        ),
        'downloadLive': downloads.liveProgress,
        'active': uploads.runningKeys.length + _downloadRuns.length,
        ..._summary,
      };
      if (!sameSnapshot(snapshot, _lastPublished) &&
          (force ||
              _lastProgressPublish == null ||
              now.difference(_lastProgressPublish!) >=
                  const Duration(milliseconds: 500))) {
        await _workerChannel.invokeMethod<void>('progress', snapshot);
        _lastPublished = snapshot;
        _lastProgressPublish = now;
      }
    } finally {
      _publishing = false;
      published.complete();
    }
  }
}
