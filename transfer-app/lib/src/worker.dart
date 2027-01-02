import 'file_worker.dart';
import 'file_provider.dart';
import 'extracted_files.dart';
import 'media_types.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'cloud139.dart';
import 'crypt_writer.dart';
import 'crypt_names.dart';
import 'direct_media.dart';
import 'queue_store.dart';
import 'saf_documents.dart';
import 'system_api.dart';
import 'upload_api.dart';
import 'transfer_progress.dart';
import 'transfer_summary.dart';
import 'task_view.dart';
import 'task_order.dart';

part 'archive_worker.dart';
part 'cleanup_worker.dart';

const workerChannel = MethodChannel('imagefind/transfer_worker');
const terminalStates = {
  'completed',
  'registered',
  'deduplicated',
  'cancelled',
  'deleting',
};
const successfulTransferStates = {'completed', 'registered', 'deduplicated'};

bool clearableTransferHistory(Map<String, dynamic> row) {
  if (row['history_hidden'] == true) return false;
  if (row['file_parent'] != null && row['file_group_completed'] != true)
    return false;
  if (row['archive_parent'] != null && row['archive_group_completed'] != true)
    return false;
  final status = row['status'];
  if (status == 'registered' ||
      (status == 'deduplicated' && row['registration_id'] != null)) {
    return row['video_id'] != null && row['organization_status'] == 'completed';
  }
  if (status == 'failed' && row['promoted'] == true) return false;
  return successfulTransferStates.contains(status) ||
      status == 'failed' ||
      status == 'cancelled';
}

void clearSuccessfulTransferError(Map<String, dynamic> row) {
  if (!successfulTransferStates.contains(row['status'])) return;
  row.remove('error');
  row.remove('retries');
  row.remove('retry_at');
}

bool pendingTask(Map<String, dynamic> task) =>
    !terminalStates.contains(task['status']) &&
    !{'paused', 'failed', 'partial_failed'}.contains(task['status']);

bool isNetworkPayloadTask(Map<String, dynamic> row) {
  if (row['file_action'] == 'delete') return false;
  switch (row['kind']) {
    case 'upload':
      return true;
    case 'download':
      return row['download_path'] == null;
    case 'archive':
      return row['target_local'] != true ||
          (row['file_target'] as Map?)?['connection_id'] != null;
    case 'file':
      final source = row['file_source'] as Map?;
      final target = row['file_target'] as Map?;
      return source?['local'] != true ||
          source?['connection_id'] != null ||
          target?['local'] != true ||
          target?['connection_id'] != null;
    default:
      return false;
  }
}

Future<void> startTransferWorker() async {
  WidgetsFlutterBinding.ensureInitialized();
  final worker = TransferWorker(await QueueStore.open());
  await worker.initialize();
  workerChannel.setMethodCallHandler(
    (call) => worker.handle(
      call.method,
      Map<String, dynamic>.from(call.arguments as Map? ?? {}),
    ),
  );
  await workerChannel.invokeMethod<dynamic>('ready');
}

const resumeBlockLabels = {
  'system_login': '请先登录 ImageFind',
  'server': '需连接任务原服务器',
  'cloud_login': '请先登录移动云盘',
  'cloud_account': '需切换任务所属云盘账号',
  'binding': '任务原绑定信息不完整，需核对原媒体库目录',
};
String canonicalTaskServer(Object? value) {
  final uri = Uri.tryParse('${value ?? ''}'.trim());
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment)
    return '';
  var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  if (path.endsWith('/api/v1'))
    path = path.substring(0, path.length - 7);
  else if (path.endsWith('/api'))
    path = path.substring(0, path.length - 4);
  final standardPort = uri.scheme == 'https' ? 443 : 80;
  return Uri(
    scheme: uri.scheme,
    host: uri.host.toLowerCase(),
    port: uri.hasPort && uri.port != standardPort ? uri.port : null,
    path: path,
  ).toString();
}

String _identity(Object? value) => '${value ?? ''}'.trim();

class TransferWorker {
  final Map<String, int> _payloadBytes = {};

  void _recordPayload(bool cellular, String direction, int bytes) {
    final key = '${cellular ? 'cellular' : 'wifi'}${direction}Transferred';
    _payloadBytes.update(key, (value) => value + bytes, ifAbsent: () => bytes);
  }

  TransferWorker(this.store, {TransferApi? api}) : api = api ?? TransferApi();
  final QueueStore store;
  final TransferApi api;
  Map<String, dynamic> config = {};
  String cloudAccount = '';
  final running = <String, UploadCancellationToken>{};
  final deletingTasks = <String, Future<void>>{};
  bool maintenanceActive = false;
  void Function()? cancelMaintenance;
  DateTime? maintenanceDeadline;
  Future<void> Function(Map<String, dynamic>, Map<String, dynamic>)?
  cleanupExecutor;
  Future<FileProvider> Function(Map<String, dynamic>)? cleanupProvider;
  int parallelFiles = 2;
  final reservedSpace = <String, int>{};
  bool coordinator(Map<String, dynamic> row) =>
      row['kind'] == 'file' &&
      (row['file_target'] as Map?)?['local'] != true &&
      (row['file_target'] as Map?)?['connection_id'] == null &&
      row['file_action'] != 'delete';
  String roundForNewTasks() {
    final scope = '${canonicalTaskServer(api.root)}|$cloudAccount';
    final current = store.setting('round:$scope');
    final rows = store.views.where((r) => r['round_id'] == current).toList();
    if (current != null &&
        rows.any((r) => !terminalStates.contains(r['status'])))
      return current;
    final id = taskId();
    store.setSetting('round:$scope', id);
    return id;
  }

  final cloudClients = <String, Cloud139>{};
  final stager = PlatformDocumentStager();
  bool switching = false;
  bool connected = false,
      wifi = false,
      wifiLeased = false,
      cellularLeased = false,
      visible = false,
      closed = false,
      ticking = false;
  int epoch = 0;
  Timer? timer;
  DateTime lastMediaPoll = DateTime(2000);
  bool mediaPolling = false;
  Future<void> initialize() async {
    parallelFiles = (int.tryParse(store.setting('parallel_files') ?? '') ?? 2)
        .clamp(1, 6);
    await reload();
    await migrateCleanup();
    recoverPausedResumes();
    for (final row in store.importParents()) {
      if (row['kind'] == 'file' &&
          row['file_import_entries'] is List &&
          row['file_import_directories'] is Map &&
          !{'cancelled', 'deleting'}.contains(row['status'])) {
        if (row['file_import_manifest_ready'] == true &&
            row['file_import_incremental'] == true &&
            store.childViews('${row['id']}').length ==
                (row['file_import_entries'] as List).length)
          continue;
        try {
          await FileTaskRunner(
            store,
            (r, status) => save(r, status: status),
            api,
          ).reconcileImportManifest(row);
        } catch (error) {
          row['error'] = errorMessage(error);
          if (row['status'] != 'paused') row['status'] = 'failed';
          store.put(row);
          continue;
        }
        if (row['status'] == 'failed' && '${row['error']}'.contains('部分导入失败')) {
          row['status'] = 'file_waiting';
          row.remove('error');
          store.put(row);
        }
      }
    }
    // Old clients could re-admit a deduplicated receipt and mislabel its absent
    // encryption plan as a changed key. Reconcile only this exact failure shape.
    for (final view
        in store.views
            .where(
              (r) => r['status'] == 'failed' && r['registration_id'] != null,
            )
            .toList()) {
      if (!owned(view)) continue;
      final row = store.get('${view['id']}')!;
      if (row['key_version'] == null &&
          row['cipher_sha'] == null &&
          row['done'] == row['size'] &&
          '${row['error']}'.contains('密钥版本已变化')) {
        row['status'] = 'reconciling_receipt';
        row.remove('retry_at');
        store.put(row);
      }
    }
    final recoverIds = store.views
        .where(
          (r) =>
              pendingTask(r) ||
              !terminalStates.contains(r['status']) && r['round_id'] == null,
        )
        .map((r) => '${r['id']}')
        .toList();
    final recoveredRound = recoverIds.isEmpty ? null : roundForNewTasks();
    for (var offset = 0; offset < recoverIds.length; offset += 200) {
      store.transaction(() {
        for (final id in recoverIds.skip(offset).take(200)) {
          final row = store.get(id);
          if (row == null) continue;
          row['round_id'] ??= recoveredRound;
          if (pendingTask(row) && row['status'] != 'file_waiting')
            row['status'] = 'waiting_system';
          store.put(row);
        }
      });
      await Future<void>.delayed(Duration.zero);
    }
    timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(tick()),
    );
  }

  void recoverPausedResumes() {
    for (final row in store.paused()) {
      if (row['status'] != 'paused' || row.remove('resume_pending') != true)
        continue;
      row['status'] = 'queued';
      row.remove('retry_at');
      store.put(row);
    }
  }

  Future<void> stopRunning() async {
    switching = true;
    for (final token in running.values) {
      token.cancel();
    }
    while (running.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> reload() async {
    final nextApi = TransferApi();
    await nextApi.restore();
    final nextConfig = Map<String, dynamic>.from(
      jsonDecode(
            await TransferApi.storage.read(key: 'transfer_binding') ?? '{}',
          )
          as Map,
    );
    String nextCloudAccount = '';
    final savedCloud = await storedMap('transfer_cloud');
    try {
      nextCloudAccount = Cloud139.accountFromAuthorization(
        '${savedCloud['authorization'] ?? ''}',
      );
    } catch (_) {
      /* Missing or invalid credentials need a cloud login, not an account switch. */
    }
    if (canonicalTaskServer(nextApi.root) != canonicalTaskServer(api.root) ||
        nextCloudAccount != cloudAccount)
      await stopRunning();
    api.root = nextApi.root;
    api.session = nextApi.session;
    config = nextConfig;
    cloudAccount = nextCloudAccount;
    switching = false;
  }

  bool independentFile(Map<String, dynamic> row) =>
      (row['kind'] == 'file' || row['kind'] == 'archive') &&
      ((row['file_target'] as Map?)?['connection_id'] != null ||
          (row['file_target'] as Map?)?['local'] == true);

  String? ownershipIssue(Map<String, dynamic> row) {
    if (independentFile(row) ||
        row['kind'] == 'local' ||
        row['kind'] == 'archive' && row['target_local'] == true)
      return null;
    final currentServer = canonicalTaskServer(api.root);
    if (currentServer.isEmpty) return 'system_login';
    if (canonicalTaskServer(row['server']) != currentServer) return 'server';
    // Collection operations only need the ImageFind session, not a selected cloud library.
    if (row['kind'] == 'collection') return null;
    if (cloudAccount.isEmpty) return 'cloud_login';
    if (_identity(row['cloud_account']).isEmpty) return 'binding';
    if (_identity(row['cloud_account']) != cloudAccount) return 'cloud_account';
    if (_identity(row['source_id']).isEmpty ||
        _identity(row['cloud_root_id']).isEmpty ||
        row['kind'] != 'download' &&
            _identity(row['binding_id']).isEmpty &&
            row['registration_id'] == null)
      return 'binding';
    return null;
  }

  bool owned(Map<String, dynamic> row) => ownershipIssue(row) == null;

  Map<String, dynamic>? repairLegacyTask(String id, [Set<String>? visiting]) {
    final row = store.get(id);
    if (row == null) return null;
    final seen = visiting ?? <String>{};
    if (!seen.add(id)) return row;
    var changed = false;
    const fields = [
      'binding_id',
      'source_id',
      'cloud_root_id',
      'cloud_account',
    ];
    for (final field in fields) {
      if (row[field] != null &&
          _identity(row[field]).isNotEmpty &&
          row[field] != _identity(row[field])) {
        row[field] = _identity(row[field]);
        changed = true;
      }
    }
    // A persisted parent is evidence for child context; never adopt another task's destination.
    final parentId = row['archive_parent'] ?? row['file_parent'];
    final parent = parentId == null
        ? null
        : repairLegacyTask('$parentId', seen);
    if (parent != null &&
        canonicalTaskServer(parent['server']) ==
            canonicalTaskServer(api.root) &&
        owned(parent)) {
      for (final field in ['server', ...fields]) {
        if (_identity(row[field]).isEmpty &&
            _identity(parent[field]).isNotEmpty) {
          row[field] = parent[field];
          changed = true;
        }
      }
    }
    // Missing legacy fields can only be filled from the exact original binding UUID on this server.
    if (_identity(row['binding_id']).isNotEmpty &&
        _identity(row['binding_id']) == _identity(config['binding_id']) &&
        canonicalTaskServer(row['server']).isNotEmpty &&
        canonicalTaskServer(row['server']) == canonicalTaskServer(api.root) &&
        cloudAccount.isNotEmpty &&
        cloudAccount == _identity(config['cloud_account'])) {
      final consistent = fields.every(
        (f) =>
            _identity(row[f]).isEmpty ||
            _identity(row[f]) == _identity(config[f]),
      );
      if (consistent) {
        for (final field in fields) {
          if (_identity(row[field]).isEmpty &&
              _identity(config[field]).isNotEmpty) {
            row[field] = _identity(config[field]);
            changed = true;
          }
        }
      }
    }
    if (changed) store.put(row);
    return row;
  }

  bool requiresNetwork(Map<String, dynamic> row) {
    if (independentFile(row)) {
      return (row['file_source'] as Map?)?['local'] != true ||
          (row['file_source'] as Map?)?['connection_id'] != null ||
          (row['file_target'] as Map?)?['connection_id'] != null;
    }
    return row['kind'] != 'local' &&
        !(row['kind'] == 'archive' && row['target_local'] == true) &&
        !(row['kind'] == 'download' &&
            row['download_path'] != null &&
            row['target_uri'] != null);
  }

  String? blocked(Map<String, dynamic> row) {
    if (!requiresNetwork(row)) return visible ? null : 'waiting_system';
    if (!isNetworkPayloadTask(row) && !visible) return 'waiting_system';
    if (!independentFile(row) && (api.root.isEmpty || !owned(row))) {
      return 'login_required';
    }
    if (!connected) return 'offline';
    final cellular = row['cellular'] == true;
    if (!wifi && !cellular) return 'waiting_wifi';
    if (!(cellular ? cellularLeased : wifiLeased)) return 'waiting_system';
    return null;
  }

  final String taskEpoch = '${DateTime.now().microsecondsSinceEpoch}';
  int _publishedRevision = 0;
  String? _summaryScope;
  TransferSummaryIndex _summaryIndex = TransferSummaryIndex();
  bool _publishing = false, _publishAgain = false;

  Map<String, dynamic> queryTasks(Map<String, dynamic> args) {
    final filter = '${args['filter'] ?? 'all'}';
    final parent = args['parent'] as String?;
    final rows = store.views
        .where((r) => owned(r) && r['history_hidden'] != true)
        .toList();
    rows.sort(
      (a, b) =>
          store.sequence('${b['id']}').compareTo(store.sequence('${a['id']}')),
    );
    final byId = {for (final row in rows) '${row['id']}': row};
    final children = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      final id = row['file_parent'] ?? row['archive_parent'];
      if (id is String) (children[id] ??= []).add(row);
    }
    bool matches(Map<String, dynamic> row, String f) =>
        matchesTaskFilter(row, f) ||
        (children[row['id']] ?? const []).any((c) => matchesTaskFilter(c, f));
    final roots = rows
        .where(
          (r) => !byId.containsKey(r['file_parent'] ?? r['archive_parent']),
        )
        .toList();
    final selected = orderedTasks(
      parent == null
          ? roots.where((r) => matches(r, filter)).toList()
          : (children[parent] ?? const []).toList(),
    );
    final counts = {
      for (final f in ['all', 'active', 'attention', 'done'])
        f: roots.where((r) => matches(r, f)).length,
    };
    if (args['keysOnly'] == true) {
      final ids = <String>{};
      final waiting = selected.map((r) => '${r['id']}').toList();
      while (waiting.isNotEmpty) {
        final id = waiting.removeLast();
        if (!ids.add(id)) continue;
        waiting.addAll((children[id] ?? const []).map((r) => '${r['id']}'));
      }
      bool eligible(Map<String, dynamic> r) =>
          r['cleanup_local_failed'] != true &&
          switch (args['operation']) {
            'pauseAll' =>
              !terminalStates.contains(r['status']) &&
                  !{'paused', 'failed'}.contains(r['status']),
            'resumeAll' => r['status'] == 'paused',
            'retryFailed' =>
              {'failed', 'partial_failed'}.contains(r['status']) ||
                  (r['failed_children'] as num? ?? 0) > 0,
            _ => true,
          };
      return {
        'keys': ids.where((id) => eligible(byId[id]!)).toList(),
        'counts': counts,
      };
    }
    final offset = ((args['offset'] as num?)?.toInt() ?? 0).clamp(
      0,
      selected.length,
    );
    final limit = ((args['limit'] as num?)?.toInt() ?? 100).clamp(1, 100);
    final page = selected
        .skip(offset)
        .take(limit)
        .map((r) => {...r, 'childCount': children[r['id']]?.length ?? 0})
        .toList();
    return {
      'items': page,
      'counts': counts,
      'total': selected.length,
      'next': offset + page.length < selected.length
          ? offset + page.length
          : null,
      'revision': store.revision,
      'epoch': taskEpoch,
    };
  }

  Future<dynamic> handle(String method, Map<String, dynamic> args) async {
    if (method == 'command' && args['action'] == 'queryTasks')
      return queryTasks(args);
    if (method == 'command' && args['action'] == 'clipboardProgress') {
      final row = store.get('${args['key']}');
      if (row == null || !owned(row)) return null;
      return {
        'id': row['id'],
        'file_removed': [
          ...row['file_removed'] as List? ?? [],
          for (final item in row['file_plan'] as List? ?? [])
            if (item['source_deleted'] == true) item['source'],
        ],
      };
    }
    if (method == 'command' && args['action'] == 'taskDetails') {
      final row = store.get('${args['key']}');
      return row != null && owned(row) ? row : null;
    }
    if (method == 'shutdown') {
      closed = true;
      cancelMaintenance?.call();
      timer?.cancel();
      for (final token in running.values) {
        token.cancel();
      }
      while (running.isNotEmpty ||
          ticking ||
          maintenanceActive ||
          mediaPolling ||
          deletingTasks.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      store.close();
      return null;
    }
    if (method == 'network') {
      epoch = (args['epoch'] as num?)?.toInt() ?? 0;
      connected = args['connected'] == true;
      wifi = args['wifi'] == true;
      wifiLeased = args['wifiLeased'] == true;
      cellularLeased = args['cellularLeased'] == true;
      visible = args['visible'] == true;
      if (!visible || !connected) cancelMaintenance?.call();
      for (final id in running.keys.toList()) {
        final row = store.view(id) ?? {};
        if (blocked(row) != null) running[row['id']]?.cancel();
      }
    }
    if (method == 'bind' ||
        (method == 'command' &&
            {'refresh', 'resumeAll', 'resume'}.contains(args['action'])))
      await reload();
    if (method == 'command') {
      final action = args['action'];
      if (action == 'refresh' && args['retry_cleanup'] == true) {
        for (final job in store.cleanupJobs()) {
          if (job['blocked'] == true &&
              {
                'permission',
                'local_permission',
                'connection',
              }.contains(job['error_code'])) {
            job.remove('blocked');
            job.remove('retry_at');
            store.putCleanup(job);
          }
        }
      }
      if (action == 'retryFailed' || action == 'retryFailedAll') {
        final keys =
            (args['keys'] as List?)?.whereType<String>().toSet() ??
            {if (args['key'] is String) args['key'] as String};
        final all = action == 'retryFailedAll' && args['keys'] == null;
        for (final row in store.all().where(
          (r) =>
              all ||
              keys.contains(r['id']) ||
              keys.contains(r['file_parent']) ||
              keys.contains(r['archive_parent']),
        )) {
          if (row['cleanup_local_failed'] == true) continue;
          if (row['status'] == 'failed')
            await resumeTask('${row['id']}', retryFailed: true);
          if (row['status'] == 'partial_failed' &&
              ownershipIssue(row) == null) {
            row['status'] = 'queued';
            row.remove('error');
            row.remove('retry_at');
            store.put(row);
          }
        }
      } else if (action == 'setParallelFiles') {
        parallelFiles = ((args['value'] as num?)?.toInt() ?? 2).clamp(1, 6);
        store.setSetting('parallel_files', '$parallelFiles');
      } else if (action == 'add') {
        final round = roundForNewTasks();
        final rows = args['tasks'] as List;
        for (var start = 0; start < rows.length; start += 200) {
          store.transaction(() {
            for (final raw in rows.skip(start).take(200)) {
              final row = Map<String, dynamic>.from(raw as Map);
              row.addAll({
                'server': api.root,
                'binding_id': config['binding_id'],
                'source_id': config['source_id'],
                'cloud_account': config['cloud_account'],
                'cloud_root_id': config['cloud_root_id'],
                'status': 'queued',
                'done': 0,
                'round_id': round,
                'client_account': cloudAccount,
                'system_device_id': api.session['device_id'],
              });
              if (!independentFile(row) &&
                  row['kind'] != 'local' &&
                  !(row['kind'] == 'archive' && row['target_local'] == true) &&
                  (config['binding_id'] == null || api.root.isEmpty))
                throw StateError('请先完成库目录绑定');
              store.put(row);
            }
          });
          await Future<void>.delayed(Duration.zero);
        }
      } else if (action == 'target') {
        final row = store.get('${args['key']}');
        if (row != null && !running.containsKey(row['id'])) {
          row['target_uri'] = args['target'];
          row['status'] = 'queued';
          row.remove('error');
          row['export_generation'] =
              (row['export_generation'] as int? ?? 0) + 1;
          store.put(row);
        }
      } else if (action == 'clearHistory' || action == 'deleteTasks') {
        reconcileParents();
        var cleared = 0;
        final failed = <String>[];
        final scope = args['scope'] as String?;
        final keys =
            args['keys'] as List? ??
            (scope == null
                ? []
                : store
                      .all()
                      .where(
                        (r) =>
                            r['file_parent'] == null &&
                            r['archive_parent'] == null,
                      )
                      .map((r) => r['id'])
                      .toList());
        for (final id in keys.whereType<String>().toSet()) {
          final row = store.get(id);
          if (row == null) continue;
          if (scope == 'success' &&
              !successfulTransferStates.contains(row['status']))
            continue;
          if (scope == 'failed' &&
              !{'failed', 'partial_failed'}.contains(row['status']))
            continue;
          if (action == 'clearHistory' && !clearableHistoryGroup(row)) continue;
          row['delete_local'] =
              action == 'deleteTasks' && args['delete_local'] == true;
          try {
            await deleteTask(row);
            cleared++;
          } catch (_) {
            failed.add(id);
            final current = store.get(id);
            if (current != null) {
              current['history_hidden'] = false;
              current['status'] = 'failed';
              current['cleanup_local_failed'] = true;
              current['error'] = '本机清理未完成，请检查存储空间或文件权限后重试';
              store.put(current);
            }
          }
        }
        await publish();
        return {
          'cleared': cleared,
          'pending': 0,
          if (failed.isNotEmpty) 'failed': failed,
        };
      } else if (action == 'resumeAll') {
        final keys = (args['keys'] as List?)?.toSet();
        final candidates = store
            .all()
            .where(
              (r) =>
                  r['status'] == 'paused' &&
                  (keys == null || keys.contains(r['id'])),
            )
            .map((r) => '${r['id']}')
            .toList();
        for (final id in candidates) {
          await resumeTask(id);
        }
        var skipped = 0, resumed = 0;
        final reasons = <String, int>{};
        for (final id in candidates) {
          final row = store.get(id);
          if (row == null) continue;
          if (row['status'] != 'paused' || row['resume_pending'] == true) {
            resumed++;
            continue;
          }
          final reason = ownershipIssue(row);
          if (reason != null) {
            skipped++;
            reasons.update(reason, (n) => n + 1, ifAbsent: () => 1);
          }
        }
        await tick();
        await publish();
        return {
          'skipped': skipped,
          'resumed': resumed,
          'blocked_reasons': reasons,
        };
      } else if (action == 'pauseAll' || action == 'cancelAll') {
        final keys = (args['keys'] as List?)?.toSet();
        for (final row in store.all()) {
          if (keys != null && !keys.contains(row['id'])) continue;
          if (!terminalStates.contains(row['status']) &&
              (action != 'pauseAll' ||
                  !{'paused', 'failed'}.contains(row['status'])))
            await change(row, action == 'pauseAll' ? 'paused' : 'cancelled');
        }
      } else if (action == 'sessionLost') {
        await stopRunning();
        api.root = '';
        api.session = {};
        config = {};
        cloudAccount = '';
        switching = false;
      } else if (args['key'] != null) {
        final row = store.get('${args['key']}');
        if (row != null) {
          if (action == 'destinationLabel') {
            row['destination_label'] = args['label'];
            row['collection_id'] = args['collection_id'];
            row['collection_parent_id'] = args['parent_id'];
            row.remove('organization_error');
            row['organization_status'] = 'pending';
            store.put(row);
          }
          if (action == 'pause') await change(row, 'paused');
          if (action == 'cancel') await change(row, 'cancelled');
          if (action == 'resume')
            await resumeTask(row['id'] as String, retryFailed: true);
          if (action == 'cellular') {
            row['cellular'] = args['allowed'] == true;
            store.put(row);
          }
        }
      }
    }
    await tick();
    if (method == 'network' ||
        (method == 'command' && args['action'] == 'refresh')) {
      await publish();
    }
    return null;
  }

  Future<void> resumeTask(String id, {bool retryFailed = false}) async {
    final row = repairLegacyTask(id);
    if (row?['cleanup_local_failed'] == true) return;
    if (row == null ||
        !(row['status'] == 'paused' ||
            retryFailed && row['status'] == 'failed'))
      return;
    final issue = ownershipIssue(row);
    if (issue != null) {
      row['resume_block_code'] = issue;
      row['resume_block_reason'] = resumeBlockLabels[issue];
      store.put(row);
      return;
    }
    row.remove('resume_block_code');
    row.remove('resume_block_reason');
    if ({'archive', 'file'}.contains(row['kind'])) {
      for (final child in store.children(id)) {
        await resumeTask(child['id'] as String, retryFailed: retryFailed);
      }
    }
    row.remove('error');
    row.remove('retry_at');
    if (running.containsKey(id)) {
      row['resume_pending'] = true;
    } else {
      row.remove('resume_pending');
      row['status'] = 'queued';
    }
    store.put(row);
  }

  Future<void> finishRun(String id, UploadCancellationToken token) async {
    if (!identical(running[id], token)) return;
    running.remove(id);
    reservedSpace.remove(id);
    final latest = store.get(id);
    if (latest != null &&
        latest['status'] == 'paused' &&
        latest.remove('resume_pending') == true) {
      latest['status'] = 'queued';
      latest.remove('error');
      latest.remove('retry_at');
      store.put(latest);
    }
    if (!closed) {
      await publish();
      unawaited(tick());
    }
  }

  Future<void> change(Map<String, dynamic> row, String status) async {
    final current = store.get('${row['id']}');
    if (current == null || successfulTransferStates.contains(current['status']))
      return;
    row = current;
    if (status == 'cancelled' && row['promoted'] == true) return;
    if ({'archive', 'file'}.contains(row['kind']) &&
        {'paused', 'cancelled'}.contains(status)) {
      for (final child
          in store
              .children('${row['id']}')
              .where(
                (c) =>
                    !terminalStates.contains(c['status']) &&
                    (status != 'paused' || c['status'] != 'failed'),
              )) {
        await change(child, status);
      }
    }
    row.remove('resume_pending');
    row['status'] = status;
    store.put(row);
    running[row['id']]?.cancel();
    if (status == 'cancelled') unawaited(cleanup(row));
  }

  Future<Cloud139> cloud(Map<String, dynamic> row) =>
      Cloud139.restore(expectedAccount: '${row['cloud_account']}');

  bool admissionSlotAvailable(Map<String, dynamic> row) {
    final coordinators = running.keys
        .where((id) => coordinator(store.view(id) ?? {}))
        .length;
    return coordinator(row)
        ? coordinators == 0
        : running.length - coordinators < parallelFiles;
  }

  final tickDiagnostics = <Map<String, int>>[];

  Future<void> tick() async {
    if (closed || ticking || switching) return;
    ticking = true;
    final watch = Stopwatch()..start();
    final readsBefore = store.fullReads, charsBefore = store.payloadCharsRead;
    var candidates = 0, admitted = 0;
    try {
      await migrateCleanup();
      reconcileParents();
      for (final candidate in store.pendingViews()) {
        candidates++;
        var row = store.view('${candidate['id']}');
        if (row == null) continue;
        if (row['status'] == 'file_waiting' &&
            row['file_import_manifest_ready'] == true &&
            row['file_import_incremental'] == true) {
          continue; // Dirty-child reconciliation alone wakes a ready coordinator.
        }
        if (!pendingTask(row) || running.containsKey(row['id'])) continue;
        final reason = blocked(row);
        if (reason != null) {
          if (row['status'] == reason) continue;
          row = store.get('${row['id']}')!;
          row['status'] = reason;
          final issue = ownershipIssue(row);
          if (issue != null) {
            row['resume_block_code'] = issue;
            row['resume_block_reason'] = resumeBlockLabels[issue];
          }
          store.put(row);
          continue;
        }
        if (row.containsKey('resume_block_code')) {
          row = store.get('${row['id']}')!;
          row.remove('resume_block_code');
          row.remove('resume_block_reason');
          store.put(row);
        }
        if ((row['retry_at'] as int? ?? 0) >
            DateTime.now().millisecondsSinceEpoch)
          continue;
        final coordinating = coordinator(row);
        if (coordinating &&
            running.keys.any((id) => coordinator(store.view(id) ?? {})))
          continue;
        if (!coordinating &&
            running.keys
                    .where((id) => !coordinator(store.view(id) ?? {}))
                    .length >=
                parallelFiles)
          continue;
        if (!fileImportChildRunnable(row)) continue;
        row = store.get('${row['id']}');
        if (row == null || !pendingTask(row) || running.containsKey(row['id']))
          continue;
        if (!coordinating &&
            row['file_import_source'] is Map &&
            !importUploadStarted(row) &&
            row['file_import_ready'] != true) {
          final required =
              (row['size'] as num? ?? 0).toInt() * 2 + 32 * 1024 * 1024;
          final cache = await store.directory('${row['id']}');
          for (final name in ['import', 'import.part']) {
            final orphan = File('${cache.path}/$name');
            if (await orphan.exists()) await orphan.delete();
          }
          final free = await FileTaskRunner.channel.invokeMethod<num>(
            'storageSpace',
          );
          if (free != null &&
              free <
                  required +
                      reservedSpace.values.fold<int>(0, (n, v) => n + v)) {
            row['status'] = 'waiting_space';
            store.put(row);
            continue;
          }
          reservedSpace['${row['id']}'] = required;
        }
        // An await above may have completed/cancelled this candidate. Claim only
        // the latest eligible generation, with no await between validation and claim.
        final latest = store.get('${row['id']}');
        if (latest == null ||
            !pendingTask(latest) ||
            running.containsKey(latest['id']) ||
            closed ||
            switching ||
            blocked(latest) != null ||
            (latest['retry_at'] as int? ?? 0) >
                DateTime.now().millisecondsSinceEpoch ||
            !admissionSlotAvailable(latest) ||
            !fileImportChildRunnable(latest)) {
          reservedSpace.remove(row['id']);
          continue;
        }
        row = latest;
        final token = UploadCancellationToken();
        admitted++;
        running[row['id'] as String] = token;
        unawaited(run(row, token));
      }
      // Admit payload work before remote maintenance, which may wait on I/O.
      // Maintenance never requests a UIDT lease or contributes payload counts.
      await processCleanup();
      if (connected &&
          !mediaPolling &&
          DateTime.now().difference(lastMediaPoll).inSeconds >= 15) {
        lastMediaPoll = DateTime.now();
        mediaPolling = true;
        unawaited(_pollMedia());
      }
      await publish();
    } catch (error) {
      debugPrint('Transfer worker: ${error.runtimeType}');
    } finally {
      tickDiagnostics.add({
        'micros': watch.elapsedMicroseconds,
        'candidates': candidates,
        'admitted': admitted,
        'fullReads': store.fullReads - readsBefore,
        'payloadChars': store.payloadCharsRead - charsBefore,
      });
      if (tickDiagnostics.length > 32) tickDiagnostics.removeAt(0);
      ticking = false;
    }
  }

  Future<void> _pollMedia() async {
    final scope = '${api.root}|$cloudAccount';
    try {
      for (final row in store.mediaPending()) {
        if (closed || !connected || scope != '${api.root}|$cloudAccount')
          return;
        if (!{'registered', 'deduplicated'}.contains(row['status']) ||
            row['registration_id'] == null ||
            !owned(row))
          continue;
        try {
          final endpoint = 'direct-transfers/${row['registration_id']}';
          var state = await api
              .map(endpoint)
              .timeout(const Duration(seconds: 15));
          if (closed || scope != '${api.root}|$cloudAccount') return;
          if (state['organization_status'] == 'pending' &&
              (state['video_id'] != null || state['job_id'] == null)) {
            state = await api
                .map('$endpoint/organize', method: 'POST')
                .timeout(const Duration(seconds: 15));
          }
          if (closed || scope != '${api.root}|$cloudAccount') return;
          final current = store.get(row['id'] as String);
          if (current == null ||
              !successfulTransferStates.contains(current['status']))
            continue;
          current['media_status'] = state['media_status'] ?? 'pending';
          current['video_id'] = state['video_id'];
          current['organization_status'] =
              state['organization_status'] ??
              (state['video_id'] != null && state['organization_error'] == null
                  ? 'completed'
                  : 'pending');
          current['organization_error'] = state['organization_error'];
          if (current['receipt_needs_verification'] == true &&
              current['organization_status'] == 'completed') {
            final proof = await api.map(
              '$endpoint/verify-content',
              method: 'POST',
            );
            if (closed || scope != '${api.root}|$cloudAccount') return;
            if (proof['verified'] != true ||
                proof['sha256'] != current['plain_sha']) {
              current['status'] = 'failed';
              current['error'] = '原登记内容校验未通过，已保留来源与任务';
            } else {
              current.remove('receipt_needs_verification');
            }
          }

          clearSuccessfulTransferError(current);
          store.put(current);
        } catch (_) {
          /* File transfer is already committed. */
        }
      }
    } catch (error) {
      debugPrint('Transfer media poll: ${error.runtimeType}');
    } finally {
      mediaPolling = false;
      if (!closed) await publish();
    }
  }

  /// Old eager queues must be reconciled by their parent before scheduling.
  bool fileImportChildRunnable(Map<String, dynamic> row) {
    if (row['file_parent'] == null) return true;
    final parent = store.view('${row['file_parent']}');
    if (parent == null || parent['has_import_manifest'] != true) return true;
    if (importUploadStarted(row)) return true;
    return parent['file_import_incremental'] == true &&
        (row['file_import_ready'] == true ||
            row['file_import_source'] is Map) &&
        !{'paused', 'cancelled', 'deleting'}.contains(parent['status']);
  }

  Future<void> publish() async {
    if (_publishing) {
      _publishAgain = true;
      return;
    }
    _publishing = true;
    try {
      do {
        _publishAgain = false;
        await _publishSnapshot();
      } while (_publishAgain && !closed);
    } catch (error) {
      debugPrint('Transfer publish: ${error.runtimeType}');
    } finally {
      _publishing = false;
    }
  }

  Future<void> _publishSnapshot() async {
    final watch = Stopwatch()..start();
    reconcileParents();
    if (closed) return;
    final rows = store.views.toList();
    final pending = rows.where((r) => owned(r) && pendingTask(r)).toList();
    final round = store.setting(
      'round:${canonicalTaskServer(api.root)}|$cloudAccount',
    );
    final scope = '${canonicalTaskServer(api.root)}|$cloudAccount|$round';
    final byId = {for (final r in rows) r['id']: r};
    final changed = store.changed.toList();
    bool current(Map<String, dynamic> r) => owned(r) && r['round_id'] == round;
    if (_summaryScope != scope) {
      _summaryScope = scope;
      _summaryIndex = TransferSummaryIndex();
      for (final row in rows.where(current)) {
        _summaryIndex.update('${row['id']}', row);
      }
    } else {
      for (final id in changed) {
        final row = byId[id];
        _summaryIndex.update(id, row != null && current(row) ? row : null);
      }
    }
    Map<String, dynamic> summary(String kind) => _summaryIndex.summary(kind);
    final transfers = pending.where(isNetworkPayloadTask);
    final wifi = transfers.where((row) => row['cellular'] != true);
    final cellular = transfers.where((row) => row['cellular'] == true);
    int estimate(Iterable<Map<String, dynamic>> rows, String direction) {
      var remaining = 0;
      for (final row in rows) {
        // Provider/file-tree operations and cloud uploads can change size
        // during enumeration, encryption, or remote deduplication.
        if (row['kind'] == 'upload') {
          final importSource = row['file_import_source'] as Map?;
          if (direction == 'Upload' ||
              (importSource != null && importSource['local'] != true)) {
            return -1;
          }
          continue;
        }
        if (row['kind'] != 'download') return -1;
        if (direction == 'Upload') continue;
        final size = (row['size'] as num?)?.toInt();
        if (size == null || size <= 0) return -1;
        remaining += (size - ((row['done'] as num?)?.toInt() ?? 0))
            .clamp(0, size)
            .toInt();
      }
      return remaining;
    }

    store.changed.clear();
    final revision = store.revision;
    final updates = changed.length > 100
        ? <Map<String, dynamic>>[]
        : changed
              .map((id) => byId[id])
              .whereType<Map<String, dynamic>>()
              .where((row) => owned(row) && row['history_hidden'] != true)
              .toList();
    final deleted = changed.length > 100
        ? <String>[]
        : [
            for (final id in changed)
              if (byId[id] == null ||
                  !owned(byId[id]!) ||
                  byId[id]!['history_hidden'] == true)
                id,
          ];
    final snapshot = <String, dynamic>{
      'epoch': taskEpoch,
      'fromRevision': _publishedRevision,
      'structureRevision': store.structureRevision,
      'revision': revision,
      'updates': updates,
      'deleted': deleted,
      'invalidate': changed.length > 100,
      'totalProgress': _summaryIndex.summary(),
      'parallelFiles': parallelFiles,
      'networkEpoch': epoch,
      'previewNetwork': '$connected:$wifi:$visible',
      'active': running.length,
      'maintenanceActive': maintenanceActive || mediaPolling ? 1 : 0,
      'runnable': pending.where((r) => blocked(r) == null).length,
      'wifiPending': wifi.length,
      'cellularPending': cellular.length,
      ..._payloadBytes,
      'wifiDownloadRemaining': estimate(wifi, 'Download'),
      'wifiUploadRemaining': estimate(wifi, 'Upload'),
      'cellularDownloadRemaining': estimate(cellular, 'Download'),
      'cellularUploadRemaining': estimate(cellular, 'Upload'),
      'uploadProgress': summary('upload'),
      'downloadProgress': summary('download'),
    };
    snapshot['performance'] = {
      'tick': tickDiagnostics.isEmpty ? null : tickDiagnostics.last,
      'rssBytes': ProcessInfo.currentRss,
      'publishMicros': watch.elapsedMicroseconds,
      'messageBytes': utf8.encode(jsonEncode(snapshot)).length,
    };
    await workerChannel.invokeMethod<void>('progress', snapshot);
    _publishedRevision = revision;
  }

  /// Reawaken coordinators after a child succeeds or is retried. The coordinator
  /// still owns commit/move verification; aggregation must never delete sources.
  void reconcileParents() {
    final dirty = store.dirtyParents.toList();
    store.dirtyParents.clear();
    for (final id in dirty) {
      final view = store.view(id);
      if (view == null || view['status'] == 'deleting') continue;
      final children = store.childViews(id);
      if (children.isEmpty) continue;
      final failed = children
          .where(
            (c) => c['status'] == 'failed' || c['status'] == 'partial_failed',
          )
          .length;
      final ready =
          view['file_import_manifest_ready'] == true &&
          children.every(importUploadComplete);
      final settledFailure =
          failed > 0 &&
          children.every(
            (c) =>
                terminalStates.contains(c['status']) ||
                c['status'] == 'failed' ||
                c['status'] == 'partial_failed',
          );
      if (view['failed_children'] == failed &&
          !(ready && view['status'] == 'file_waiting') &&
          !(settledFailure && view['status'] == 'file_waiting') &&
          !(view['status'] == 'partial_failed' && failed == 0))
        continue;
      final parent = store.get(id);
      if (parent == null) continue;
      var changed = parent['failed_children'] != failed;
      if (ready && parent['status'] == 'file_waiting') {
        parent['status'] = 'queued';
        parent.remove('retry_at');
        changed = true;
      } else if (settledFailure && parent['status'] == 'file_waiting') {
        parent['status'] = 'partial_failed';
        changed = true;
      }
      parent['failed_children'] = failed;
      if (parent['status'] == 'partial_failed' &&
          failed == 0 &&
          !children.any((c) => c['status'] == 'cancelled')) {
        parent['status'] = 'queued';
        parent.remove('retry_at');
        parent.remove('error');
        changed = true;
      }
      if (successfulTransferStates.contains(parent['status']) && failed == 0) {
        changed = changed || parent.containsKey('error');
        clearSuccessfulTransferError(parent);
      }
      if (changed) store.put(parent);
    }
  }

  bool clearableHistoryGroup(Map<String, dynamic> row) {
    if (row['status'] != 'partial_failed' && !clearableTransferHistory(row))
      return false;
    if (row['history_hidden'] == true || running.containsKey(row['id']))
      return false;
    final children = store.children('${row['id']}');
    return (children.isEmpty && row['status'] != 'partial_failed') ||
        children.isNotEmpty &&
            children.every(
              (c) =>
                  !running.containsKey(c['id']) &&
                  {
                    'failed',
                    'cancelled',
                    ...successfulTransferStates,
                  }.contains(c['status']) &&
                  !(c['status'] == 'failed' && c['promoted'] == true) &&
                  (!{'registered', 'deduplicated'}.contains(c['status']) ||
                      c['organization_status'] == 'completed'),
            );
  }

  void save(Map<String, dynamic> row, {String? status}) {
    final latest = store.get(row['id'] as String);
    if (latest == null) return;
    if (successfulTransferStates.contains(latest['status']) &&
        !successfulTransferStates.contains(status ?? row['status']))
      return;
    if ({'cancelled', 'deleting'}.contains(latest['status']) ||
        latest['status'] == 'paused' &&
            !(successfulTransferStates.contains(status) &&
                row['commit_receipt'] == true))
      row['status'] = latest['status'];
    else if (status != null) {
      if (row['status'] != status) {
        row['speed'] = null;
        row['speed_sample_at'] = null;
      }
      row['status'] = status;
    }
    if (latest['status'] == 'deleting') {
      row['history_hidden'] = latest['history_hidden'];
      row['delete_local'] = latest['delete_local'];
      row['status_before_delete'] = latest['status_before_delete'];
    }
    if (latest['resume_pending'] == true && latest['status'] == 'paused') {
      row['resume_pending'] = true;
    } else {
      row.remove('resume_pending');
    }
    for (final field in ['resume_block_code', 'resume_block_reason']) {
      if (latest.containsKey(field)) {
        row[field] = latest[field];
      } else {
        row.remove(field);
      }
    }
    row['cellular'] = latest['cellular'] ?? row['cellular'];
    clearSuccessfulTransferError(row);
    store.put(row);
  }

  Future<void> run(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    Cloud139? provider;
    Timer? heartbeat;
    try {
      if (row['kind'] == 'file') {
        final cellular = row['cellular'] == true;
        await FileTaskRunner(
          store,
          (r, s) => save(r, status: s),
          api,
          onPayloadBytes: (direction, bytes) =>
              _recordPayload(cellular, direction, bytes),
        ).run(row, token);
        return;
      }
      if (row['kind'] == 'archive') {
        await runArchive(row, token);
        return;
      }
      if (row['kind'] == 'local') {
        save(row, status: 'copying');
        await copyToTarget(row, token);
        row['done'] = row['size'];
        save(row, status: 'completed');
        return;
      }
      if (row['kind'] == 'collection') {
        save(row, status: 'organizing');
        row['operation_result'] = await api.map(
          'collections/operations',
          method: 'POST',
          data: {
            ...Map<String, dynamic>.from(row['operation'] as Map),
            'request_id': row['id'],
          },
        );
        save(row, status: 'completed');
        return;
      }
      if (row['kind'] == 'download' &&
          row['download_path'] != null &&
          await File('${row['download_path']}').exists()) {
        if (row['target_uri'] != null) {
          save(row, status: 'exporting');
          await copyToTarget(row, token);
        }
        save(row, status: 'completed');
        return;
      }
      if (row['kind'] == 'upload' &&
          row['registration_id'] != null &&
          row['key_version'] == null) {
        final receipt = await api.map(
          'direct-transfers/${row['registration_id']}',
        );
        if (closed || token.isCancelled) throw const UploadPaused();
        if (receipt['id'] != row['registration_id'] ||
            !{'registered', 'deduplicated'}.contains(receipt['status']) ||
            receipt['plaintext_size'] != row['size'] ||
            row['target_key'] != null &&
                receipt['target_key'] != row['target_key']) {
          throw StateError('原登记结果尚未确认，已保留任务，请稍后核对');
        }
        if (receipt['organization_status'] != 'completed' ||
            receipt['video_id'] == null) {
          row.addAll({
            'commit_receipt': true,
            'receipt_needs_verification': true,
            'done': row['size'],
            'video_id': receipt['video_id'],
            'media_status': receipt['media_status'] ?? 'pending',
            'organization_status': receipt['organization_status'] ?? 'pending',
          });
          save(row, status: '${receipt['status']}');
          return; // Media maintenance verifies the receipt when organization finishes.
        }
        final proof = await api.map(
          'direct-transfers/${row['registration_id']}/verify-content',
          method: 'POST',
        );
        if (token.isCancelled || closed) throw const UploadPaused();
        if (proof['verified'] != true || proof['sha256'] != row['plain_sha']) {
          throw StateError('原登记内容校验未通过，已保留来源与任务');
        }
        row.addAll({
          'commit_receipt': true,
          'done': row['size'],
          'video_id': receipt['video_id'],
          'media_status': receipt['media_status'] ?? 'pending',
          'organization_status': receipt['organization_status'] ?? 'pending',
          'organization_error': receipt['organization_error'],
        });
        save(row, status: '${receipt['status']}');
        await discardLocal(row).catchError((Object _) {});
        return;
      }
      provider = await cloud(row);
      cloudClients[row['id'] as String] = provider;
      if (row['kind'] == 'download') {
        await download(row, provider, token);
        return;
      }
      final cellular = row['cellular'] == true;
      await FileTaskRunner(
        store,
        (r, status) => save(r, status: status),
        api,
        onPayloadBytes: (direction, bytes) =>
            _recordPayload(cellular, direction, bytes),
      ).prepareImportChild(row, token);
      final dir = await store.directory(row['id'] as String);
      File? source;
      if (row['cipher_sha'] == null && row['promoted'] != true) {
        save(row, status: 'preparing');
        final previousPath = row['local_path']?.toString() ?? '';
        if (previousPath.isEmpty ||
            previousPath.startsWith('/proc/self/fd/') ||
            !await File(previousPath).exists()) {
          row.remove('plain_sha');
          token.onCancel(() {
            unawaited(stager.cancel(row['id'] as String));
          });
          row['local_path'] = await stager.stage(
            key: row['id'] as String,
            uri: row['uri'] as String,
            filename: row['name'] as String,
          );
          save(row);
        }
        source = File(row['local_path'] as String);
        if (row['plain_sha'] == null) {
          save(row, status: 'hashing');
          final stream = source.openRead().map((bytes) {
            if (token.isCancelled) throw const UploadPaused();
            return bytes;
          });
          row['plain_sha'] = (await sha256.bind(stream).first).toString();
          row['size'] = await source.length();
          save(row);
        }
      }
      if (token.isCancelled) throw const UploadPaused();
      if (row['registration_id'] == null) {
        final plan = await api.map(
          'direct-transfers/prepare',
          method: 'POST',
          data: {
            'client_id': row['id'],
            'binding_id': row['binding_id'],
            'source_id': row['source_id'],
            'directory': row['directory'] ?? '',
            'collection_id': row['collection_id'],
            'collection_parent_id': row['collection_parent_id'],
            'filename': row['name'],
            'plaintext_sha256': row['plain_sha'],
            'plaintext_size': row['size'],
          },
        );
        if (plan['status'] == 'deduplicated') {
          row['commit_receipt'] = true;
          row['video_id'] = plan['video_id'];
          row['media_status'] = plan['media_status'] ?? 'pending';
          row['organization_status'] =
              plan['organization_status'] ??
              (plan['registration_id'] == null && plan['video_id'] != null
                  ? 'completed'
                  : 'pending');
          row['existing_path'] = plan['target_key'];
          row['registration_id'] = plan['registration_id'];
          row['done'] = row['size'];
          save(row, status: 'deduplicated');
          await discardLocal(row).catchError((Object _) {});
          return;
        }
        if (plan['status'] == 'waiting_duplicate') {
          row['retry_at'] = DateTime.now()
              .add(const Duration(seconds: 30))
              .millisecondsSinceEpoch;
          save(row, status: 'waiting_duplicate');
          return;
        }
        row.addAll({
          'registration_id': plan['id'],
          'physical_key': plan['physical_key'],
          'target_key': plan['target_key'],
          'key_version': plan['key_version'],
        });
        save(row);
      }
      await api.map(
        'direct-transfers/${row['registration_id']}/heartbeat',
        method: 'POST',
      );
      heartbeat = Timer.periodic(const Duration(minutes: 5), (_) async {
        try {
          await api.map(
            'direct-transfers/${row['registration_id']}/heartbeat',
            method: 'POST',
          );
        } catch (_) {
          token.cancel();
        }
      });
      final config = await api.crypto(row['source_id'] as String);
      if (row['key_version'] == null)
        throw StateError('上传计划缺少密钥版本，已保留任务，请核对原登记结果');
      if (config['key_version'] != row['key_version'])
        throw StateError('密钥版本已变化，请重新绑定并创建任务');
      final localPhysical = await encodePath(
        config,
        row['target_key'] as String,
      );
      if (localPhysical != row['physical_key'])
        throw StateError('手机与系统的路径加密配置不一致');
      var encrypted = File('${dir.path}/payload.crypt');
      if (row['cipher_sha'] == null) {
        save(row, status: 'encrypting');
        num? free;
        try {
          free = await const MethodChannel(
            'imagefind/transfer_permissions',
          ).invokeMethod<num>('freeBytes');
          if (free == null || free < 0) throw StateError('空间查询无效');
        } catch (_) {
          throw StateError('无法查询手机可用空间，请重试');
        }
        if (free < encryptedSize(row['size'] as int) + 32 * 1024 * 1024)
          throw StateError('手机空间不足，无法准备加密文件');
        final nonce = row['nonce'] == null
            ? List.generate(24, (_) => Random.secure().nextInt(256))
            : base64Decode(row['nonce'] as String);
        row['nonce'] = base64Encode(nonce);
        save(row);
        if (config['encoding'] == 'identity') {
          encrypted = source!;
          row['cipher_path'] = source.path;
          row['cipher_sha'] = row['plain_sha'];
        } else {
          var lastPreparationSave = DateTime.now();
          row['cipher_sha'] = await encryptVideo(
            source: source!,
            output: encrypted,
            expectedPlainSha: row['plain_sha'] as String,
            keyBytes: base64Decode(config['crypt']['data_key_b64'] as String),
            nonce: Uint8List.fromList(nonce),
            token: token,
            progress: (n, total) {
              row['preparation_progress'] = n / total;
              if (DateTime.now()
                      .difference(lastPreparationSave)
                      .inMilliseconds >=
                  1000) {
                save(row);
                lastPreparationSave = DateTime.now();
              }
            },
          );
          row['cipher_path'] = encrypted.path;
        }
        save(row);
      } else {
        encrypted = File(row['cipher_path'] as String);
      }
      if (token.isCancelled) throw const UploadPaused();
      if (row['promoted'] != true) {
        final stageName = '.imagefind-upload-${row['id']}';
        final staging = await provider.directory(
          row['cloud_root_id'] as String,
          stageName,
          create: true,
        );
        final physical = row['physical_key'] as String;
        final fileName = physical.split('/').last;
        final session = Map<String, dynamic>.from(
          row['cloud_session'] as Map? ?? {},
        );
        row['cloud_session'] = session;
        save(row, status: 'uploading');
        var last = DateTime.now();
        final rate = TransferRate()
          ..sample((row['done'] as num?)?.toInt() ?? 0);
        await provider.upload(
          encrypted,
          staging,
          fileName,
          row['cipher_sha'] as String,
          session,
          token: token,
          checkpoint: () async {
            save(row);
          },
          onPayloadBytes: (bytes) => _recordPayload(cellular, 'Upload', bytes),
          progress: (n, total) {
            final now = DateTime.now();
            row['done'] = ((row['size'] as int) * n / total).floor();
            rate.sample(row['done'] as int);
            if (now.difference(last).inMilliseconds >= 1000) {
              row['speed'] = rate.bytesPerSecond;
              row['speed_sample_at'] = now.millisecondsSinceEpoch;
              last = now;
              save(row);
            }
          },
        );
        if (token.isCancelled) throw const UploadPaused();
        await api.map(
          'direct-transfers/${row['registration_id']}/heartbeat',
          method: 'POST',
        );
        final parts = physical.split('/');
        parts.removeLast();
        final target = await provider.directory(
          row['cloud_root_id'] as String,
          parts.join('/'),
          create: true,
        );
        final existing = await provider.child(target, fileName);
        if (existing != null && existing['fileId'] != session['fileId'])
          throw StateError('目标文件已存在，已保留暂存文件，请重新选择目标');
        if (token.isCancelled) throw const UploadPaused();
        row['move_pending'] = true;
        save(row, status: 'registering');
        if (token.isCancelled) throw const UploadPaused();
        if (existing == null)
          await provider.move('${session['fileId']}', target);
        // Persist uploaded bytes before waiting for the asynchronous move.
        // A restart retries promotion/registration, not the payload upload.
        row['move_pending'] = true;
        save(row, status: 'registering');
        await provider.confirmMove(
          target,
          fileName,
          '${session['fileId']}',
          await encrypted.length(),
          token: token,
        );
        row['promoted'] = true;
        row['move_pending'] = false;
        save(row, status: 'registering');
        // Empty temporary folders may be removed independently of final file registration.
        try {
          await provider.trash(staging);
        } catch (_) {
          /* Empty folder only. */
        }
      }
      save(row, status: 'registering');
      final receipt = await api.map(
        'direct-transfers/${row['registration_id']}/complete',
        method: 'POST',
        data: {
          'cloud_file_id': row['cloud_session']['fileId'],
          'ciphertext_sha256': row['cipher_sha'],
        },
      );
      row['commit_receipt'] = true;
      row['media_status'] = receipt['media_status'] ?? 'pending';
      row['video_id'] = receipt['video_id'];
      row['organization_status'] = receipt['organization_status'] ?? 'pending';
      row['organization_error'] = receipt['organization_error'];
      row['done'] = row['size'];
      row['speed'] = 0;
      save(row, status: 'registered');
      await discardLocal(row).catchError((Object _) {});
    } catch (error) {
      final state = store.get(row['id'] as String)?['status'];
      if ({'paused', 'cancelled'}.contains(state)) {
        row['status'] = state;
        save(row);
      } else if (token.isCancelled)
        save(row, status: blocked(row) ?? 'waiting_system');
      else {
        row['failure_stage'] = row['status'];
        row['error_kind'] =
            error is FileSystemException || error is DocumentStageException
            ? 'source'
            : error is SocketException || error is DioException
            ? 'network'
            : error is PlatformException
            ? 'permission'
            : 'operation';
        row['error'] = errorMessage(error);
        row['speed'] = 0;
        final retryable =
            error is SocketException ||
            (error is DioException &&
                (error.response == null ||
                    {
                      408,
                      409,
                      429,
                      500,
                      502,
                      503,
                      504,
                    }.contains(error.response?.statusCode)));
        final terminalRegistrationError =
            error is DioException &&
            {400, 403, 404, 410, 422}.contains(error.response?.statusCode);
        final retries = (row['retries'] as int? ?? 0) + 1;
        row['retries'] = retries;
        if (!terminalRegistrationError &&
            (row['promoted'] == true ||
                row['move_pending'] == true ||
                retryable) &&
            retries <= 8) {
          row['retry_at'] = DateTime.now()
              .add(Duration(seconds: min(300, 2 << retries)))
              .millisecondsSinceEpoch;
          save(
            row,
            status: row['promoted'] == true || row['move_pending'] == true
                ? 'registering'
                : 'retrying',
          );
        } else
          save(row, status: 'failed');
      }
    } finally {
      heartbeat?.cancel();
      provider?.close();
      cloudClients.remove(row['id']);
      await finishRun(row['id'] as String, token);
    }
  }

  Future<void> discardLocal(Map<String, dynamic> row) async {
    for (final path in [
      row['local_path'],
      row['cipher_path'],
    ].whereType<String>().toSet()) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> forgetFileOperation(Map<String, dynamic> row) async {
    try {
      await const MethodChannel('imagefind/saf').invokeMethod<void>(
        'forgetFileOperation',
        {'key': '${row['id']}_${row['export_generation'] ?? 0}'},
      );
    } on MissingPluginException {
      /* Legacy host has no journal. */
    }
  }

  Future<void> copyToTarget(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    final key = '${row['id']}_${row['export_generation'] ?? 0}';
    token.onCancel(() => unawaited(stager.cancel(key)));
    final result = await const MethodChannel('imagefind/saf')
        .invokeMapMethod<String, dynamic>('copyVideo', {
          'key': key,
          'uri': row['kind'] == 'local' ? row['uri'] : row['download_path'],
          'target': row['target_uri'],
          'name': row['name'],
          'relativePath': row['relative_path'] ?? '',
          'conflict': row['conflict'] ?? 'rename',
          'move': row['kind'] == 'local' && row['move'] == true,
        });
    row['export_uri'] = result?['uri'];
    row['done'] = result?['size'] ?? row['size'];
    row['size'] = row['done'];
    save(row);
  }

  Future<void> download(
    Map<String, dynamic> row,
    Cloud139 provider,
    UploadCancellationToken token,
  ) async {
    if (row['video_id'] != null && row['key'] == null) {
      final resolved = await api.map(
        'direct-transfers/catalog/videos/${row['video_id']}?source_id=${Uri.encodeComponent(row['source_id'] as String)}',
      );
      row['key'] = resolved['key'];
      row['size'] = resolved['size'];
      row['name'] = resolved['name'];
      store.put(row);
    }
    final config = await api.crypto(row['source_id'] as String);
    final physical = await encodePath(config, row['key'] as String);
    final pieces = physical.split('/');
    final fileName = pieces.removeLast();
    final parent = await provider.directory(
      row['cloud_root_id'] as String,
      pieces.join('/'),
    );
    final file = await provider.child(parent, fileName);
    if (file == null || file['type'] == 'folder') throw StateError('网盘文件不存在');
    Future<DirectAccessManifest> manifest() async {
      final current = await api.crypto(row['source_id'] as String);
      if (current['key_version'] != config['key_version'])
        throw StateError('下载期间库密钥已变化');
      return DirectAccessManifest.fromJson({
        'encoding': current['encoding'],
        'url': await provider.downloadUrl('${file['fileId']}'),
        'headers': <String, String>{},
        'file_name': row['name'],
        'content_type': fileMime('${row['name']}'),
        'plaintext_size': row['size'],
        'ciphertext_size': file['size'],
        'crypt': current['crypt'],
        'sha256': row['plain_sha'],
      });
    }

    final dir = await store.directory(row['id'] as String);
    final partial = File('${dir.path}/download.part');
    save(row, status: 'downloading');
    var last = DateTime.now();
    final offset = await partial.exists() ? await partial.length() : 0;
    final rate = TransferRate()..sample(offset);
    await downloadDirectMedia(
      manifest: await manifest(),
      refresh: manifest,
      partialPath: partial.path,
      offset: offset,
      cancelled: token,
      onPayloadBytes: (bytes) =>
          _recordPayload(row['cellular'] == true, 'Download', bytes),
      onProgress: (n, total) {
        row['done'] = n;
        final now = DateTime.now();
        rate.sample(n);
        if (now.difference(last).inMilliseconds >= 1000) {
          row['speed'] = rate.bytesPerSecond;
          row['speed_sample_at'] = now.millisecondsSinceEpoch;
          last = now;
          save(row);
        }
      },
    );
    if (token.isCancelled) throw const UploadPaused();
    final complete = await partial.rename('${dir.path}/${row['name']}');
    row['download_path'] = complete.path;
    row['done'] = row['size'];
    row['speed'] = 0;
    if (row['target_uri'] != null) {
      save(row, status: 'exporting');
      await copyToTarget(row, token);
    }
    save(row, status: 'completed');
  }
}
