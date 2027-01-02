import 'dart:async';
import 'update_coalescing.dart';
import 'dart:convert';
import 'dart:io';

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
  bool _leased = false, _wifi = false, _connected = false;
  bool _thermalPause = false;
  bool _authenticated = false, _closed = false, _engineAuthenticated = false;
  Map<String, dynamic> _scheduleReasons = const {};
  Timer? _tick, _progress;
  void Function()? _stopUploadUpdates;
  StreamSubscription<List<OfflineEntry>>? _downloadUpdates;
  Object? _uploadStates, _downloadStates;
  final _deletedTaskIds = <String>{};
  int _lastSentTaskRevision = 0;
  void _deleted(String kind, String key) {
    _deletedTaskIds.add('$kind:$key');
    _taskRevision++;
  }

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
      workerMode: true,
      wakeLock: (_) async {},
      acquirePermit: permits.acquire,
    );
    uploads.eligibleKeys = {};
    downloads = OfflineDownloadController(
      api,
      database,
      acquirePermit: permits.acquire,
    );
    // A process can disappear at any instruction. Only durable user pauses
    // stay paused; an interrupted writer is safe to reconcile and claim again.
    for (final row in await database.uploadQueue(
      pendingOnly: true,
      lightweight: true,
    )) {
      if (_transient(row.status))
        await _uploadStatus(row.key, 'system_interrupted');
    }
    for (final row in await database.downloadQueue(pendingOnly: true)) {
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
      _taskRevision++;
      unawaited(_publish(force: true));
    }, fireImmediately: false);
    _downloadUpdates = database.watchDownloads().listen((rows) {
      final states = {
        for (final row in rows) row.videoId: [row.status, row.error],
      };
      if (sameSnapshot(states, _downloadStates)) return;
      _downloadStates = states;
      _taskRevision++;
      unawaited(_publish(force: true));
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_thermalPause && !_reconcileQueued) {
        _reconcileQueued = true;
        unawaited(
          _enqueue(_reconcile)
              .catchError((Object _) {})
              .whenComplete(() => _reconcileQueued = false),
        );
      }
    });
    _progress = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!_closed && !_thermalPause) unawaited(_publish());
    });
  }

  bool _reconcileQueued = false;

  Future<void> _enqueue(Future<void> Function() work) {
    final operation = _serial.then((_) => work());
    _serial = operation.catchError((Object error, StackTrace stack) {
      debugPrint('[imagefind background] $error\n$stack');
    });
    return operation;
  }

  Future<dynamic> handle(String method, Map<String, dynamic> args) async {
    if (method == 'command' && args['action'] == 'queryTasks') {
      await _serial;
      if (_closed) return {'items': <Object>[], 'total': 0, 'next': null};
      final page = await database.taskPage(
        api.serverRoot,
        kind: args['kind'] == 'download' ? 'download' : 'upload',
        filter: '${args['filter'] ?? 'all'}',
        offset: (args['offset'] as num?)?.toInt() ?? 0,
        limit: (args['limit'] as num?)?.toInt() ?? 100,
      );
      return {...page, 'epoch': _taskEpoch, 'revision': _taskRevision};
    }
    return _handle(method, args);
  }

  Future<void> _handle(String method, Map<String, dynamic> args) =>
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
          _leased = args['leased'] == true;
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
          _taskRevision++;
        }
        await _reconcile();
      });

  Future<void> _command(Map<String, dynamic> args) async {
    final action = '${args['action']}';
    final kind = '${args['kind']}';
    final key = '${args['key']}';
    if (action == 'bulk') {
      final commands = (args['commands'] as List? ?? [])
          .map((r) => Map<String, dynamic>.from(r as Map))
          .toList();
      if (commands.length > 200 ||
          commands.any(
            (c) => !{
              'pause',
              'resume',
              'cancel',
              'delete',
              'clearHistory',
              'clearServerHistory',
            }.contains(c['action']),
          ))
        throw const ApiException('批量操作参数无效');
      uploads.eligibleKeys = {};
      await uploads.deferRefresh(() async {
        for (final command in commands) {
          await _command(command);
        }
      });
      return;
    }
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
      final tasks = await (database.select(
        database.uploadEntries,
      )..where((r) => r.uploadId.equals(uploadId))).get();
      for (final task in tasks) {
        final owner = await database.transferContext('upload', task.key);
        if (owner?['server'] != api.serverRoot ||
            !{
              'received',
              'completed',
              'failed',
              'cancelled',
            }.contains(task.status))
          continue;
        if (task.status == 'received') {
          await database.removeUpload(task.key);
        } else {
          await uploads.clearHistory(task.key);
        }
        _deleted('upload', task.key);
      }
      await database.clearLinkedUploadHistory(uploadId, server: api.serverRoot);
      _deleted('server', uploadId);
      return;
    }
    if (action == 'clearHistory') {
      if (kind == 'download') {
        await downloads.clearHistory(key);
      } else {
        await uploads.clearHistory(key);
      }
      _deleted(kind, key);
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
        _deleted(kind, key);
      } else if (action == 'delete') {
        await downloads.remove(key);
        _deleted(kind, key);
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

  Future<String?> _blocked(
    String kind,
    String key, [
    Map<String, dynamic>? known,
  ]) async {
    var context = known ?? await database.transferContext(kind, key);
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
      leased: _leased,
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

  Future<void> _reconcile() async {
    if (_closed) return;
    if (_engineAuthenticated && !uploads.isAuthenticated) {
      _authenticated = false;
      _engineAuthenticated = false;
      uploads.eligibleKeys = {};
    }
    final allowed = <String>{};
    if (_authenticated && api.serverRoot != null)
      await database.prepareSchedulerContexts(api.serverRoot!, uidt: uidt);
    final contexts = await database.transferContexts();
    final statusChanges = <(String, String, String, String?)>[];
    final rows = await database.uploadQueue(
      pendingOnly: true,
      lightweight: true,
    );
    // Block new claims BEFORE cancelling an in-flight request.
    uploads.eligibleKeys = allowed;
    for (final row in rows) {
      if (!_pending(row.status)) continue;
      final reason = await _blocked(
        'upload',
        row.key,
        contexts['upload:${row.key}'],
      );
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
          statusChanges.add(('upload', row.key, reason, _message(reason)));
        }
      } else {
        allowed.add(row.key);
        if (_waiting(row.status))
          statusChanges.add(('upload', row.key, 'queued', null));
      }
    }
    final uploadStatusesChanged = statusChanges.isNotEmpty;
    if (uploadStatusesChanged) _taskRevision++;
    await database.applyTransferStatuses(statusChanges);
    statusChanges.clear();
    if (allowed.isNotEmpty) {
      await uploads.refresh();
      if (!_engineAuthenticated) {
        _engineAuthenticated = true;
        uploads.onAuthenticated();
      } else {
        uploads.dispatch();
      }
    }
    if (allowed.isEmpty && uploadStatusesChanged) await uploads.refresh();
    final downloadRows = await database.downloadQueue(pendingOnly: true);
    for (final row in downloadRows) {
      if (!_pending(row.status)) continue;
      final reason = await _blocked(
        'download',
        row.videoId,
        contexts['download:${row.videoId}'],
      );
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
          statusChanges.add((
            'download',
            row.videoId,
            reason,
            _message(reason),
          ));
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
    await database.applyTransferStatuses(statusChanges);
    _acknowledgedNetworkEpoch = _networkEpoch;
    await _publish();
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

  int _taskRevision = 0;
  final String _taskEpoch = '${DateTime.now().microsecondsSinceEpoch}';
  Object? _lastPublished;
  DateTime? _lastProgressPublish;
  bool _publishing = false, _forcePublishPending = false;
  Completer<void>? _publishDone;
  Map<String, Object> _summary = {};
  List<Map<String, dynamic>> _uploadBatch = [], _downloadBatch = [];
  DateTime _lastSummary = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _publish({bool force = false}) async {
    if (_closed) return;
    if (_publishing) {
      _forcePublishPending = _forcePublishPending || force;
      return;
    }
    _publishing = true;
    final published = _publishDone = Completer<void>();
    final watch = Stopwatch()..start();
    try {
      final now = DateTime.now();
      if (force || now.difference(_lastSummary) >= const Duration(seconds: 1)) {
        _lastSummary = now;
        var wifiPending = 0, cellularPending = 0, total = 0, done = 0;
        var runnable = 0;
        final metadata = await database.transferQueueMetadata();
        final batchItems = <String, List<Map<String, dynamic>>>{
          'upload': [],
          'download': [],
        };
        for (final item in metadata) {
          if (!_authenticated || item['server'] != api.serverRoot) continue;
          final kind = item['kind'] as String;
          batchItems[kind]!.add({
            'task_key': item['task_key'],
            'status': item['status'],
            'size': item['size'],
            'done': item['done'],
          });
          if (!_pending('${item['status']}')) continue;
          if (item['cellular'] == 1) {
            cellularPending++;
          } else {
            wifiPending++;
          }
          total += (item['size'] as num).toInt();
          done += (item['done'] as num).toInt();
          if (!_thermalPause &&
              transferBlockingReason(
                    authenticated: item['account'] == 'admin',
                    connected: _connected,
                    wifi: _wifi,
                    cellular: item['cellular'] == 1,
                    leased: _leased,
                    schedulerReason:
                        '${_scheduleReasons[item['cellular'] == 1 ? 'cellular' : 'wifi'] ?? 'waiting_system'}',
                  ) ==
                  null)
            runnable++;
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
          'runnable': runnable,
          'wifiPending': wifiPending,
          'cellularPending': cellularPending,
          'totalBytes': total,
          'doneBytes': done,
        };
      }
      final snapshot = <String, dynamic>{
        'networkEpoch': _acknowledgedNetworkEpoch,
        'taskRevision': _taskRevision,
        'epoch': _taskEpoch,
        'uploads': [
          for (final task in uploads.tasks.where(
            (t) => uploads.runningKeys.contains(t.key),
          ))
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
      final deletedIds = _deletedTaskIds.toList();
      snapshot.addAll({
        'fromRevision': _lastSentTaskRevision,
        'revision': _taskRevision,
        'invalidate': _lastSentTaskRevision != _taskRevision,
        'deleted': deletedIds.length <= 100 ? deletedIds : <String>[],
        'updates': [
          for (final row in snapshot['uploads'] as List)
            {'kind': 'upload', ...row as Map},
          for (final entry in downloads.liveProgress.entries)
            {'kind': 'download', 'key': entry.key, ...entry.value},
        ],
      });
      if (!sameSnapshot(snapshot, _lastPublished) &&
          (force ||
              _lastProgressPublish == null ||
              now.difference(_lastProgressPublish!) >=
                  const Duration(milliseconds: 500))) {
        snapshot['performance'] = {
          'rssBytes': ProcessInfo.currentRss,
          'publishMicros': watch.elapsedMicroseconds,
          'messageBytes': utf8.encode(jsonEncode(snapshot)).length,
        };
        await _workerChannel.invokeMethod<void>('progress', snapshot);
        _lastPublished = Map<String, dynamic>.from(snapshot)
          ..remove('performance');
        _lastProgressPublish = now;
        _lastSentTaskRevision = snapshot['revision'] as int;
        _deletedTaskIds.removeAll(deletedIds);
      }
    } catch (error) {
      debugPrint('Transfer publish: ${error.runtimeType}');
    } finally {
      _publishing = false;
      published.complete();
      if (_forcePublishPending && !_closed) {
        _forcePublishPending = false;
        unawaited(_publish(force: true));
      }
    }
  }
}
