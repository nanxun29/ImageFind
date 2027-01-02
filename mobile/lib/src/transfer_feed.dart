import 'dart:async';
import 'update_coalescing.dart';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'state.dart';
import 'upload_api.dart';
import 'upload_engine.dart';

/// One row of the transfer centre.
///
/// A device upload and its server-side task are the same unit of work, so they
/// share a row keyed by the server upload id as soon as one exists.  Without
/// that merge the list showed a local row stuck at 100% while the server was
/// still transferring, which is exactly what looked like a hang.
class UploadRow {
  const UploadRow({
    required this.key,
    required this.filename,
    required this.status,
    required this.progress,
    required this.sizeBytes,
    required this.bytesSent,
    this.uploadId,
    this.thumbnailUrl,
    this.videoId,
    this.localPath,
    this.title = '',
    this.sourcePath = '',
    this.error,
    this.stageLabel,
    this.stages = const [],
    this.bytesPerSecond = 0,
    this.byteProgressUnknown = false,
    this.isDevice = false,
    this.canPause = false,
    this.canResume = false,
    this.canCancel = false,
    this.canRetry = false,
    this.requiresReselect = false,
    this.deduplicated = false,
    this.received = false,
  });

  Object get structure => [
    key,
    filename,
    status,
    sizeBytes,
    uploadId,
    thumbnailUrl,
    videoId,
    localPath,
    title,
    sourcePath,
    error,
    stageLabel,
    stages,
    byteProgressUnknown,
    isDevice,
    canPause,
    canResume,
    canCancel,
    canRetry,
    requiresReselect,
    deduplicated,
    received,
  ];

  UploadRow withProgress(DeviceUploadTask task) => UploadRow(
    key: key,
    filename: filename,
    status: status,
    progress: task.sizeBytes > 0
        ? (task.bytesSent / task.sizeBytes).clamp(0, 1)
        : 0,
    sizeBytes: sizeBytes,
    bytesSent: task.bytesSent,
    bytesPerSecond: task.bytesPerSecond,
    uploadId: uploadId,
    thumbnailUrl: thumbnailUrl,
    videoId: videoId,
    localPath: localPath,
    title: title,
    sourcePath: sourcePath,
    error: error,
    stageLabel: stageLabel,
    stages: stages,
    byteProgressUnknown: byteProgressUnknown,
    isDevice: isDevice,
    canPause: canPause,
    canResume: canResume,
    canCancel: canCancel,
    canRetry: canRetry,
    requiresReselect: requiresReselect,
    deduplicated: deduplicated,
    received: received,
  );

  /// Stable list identity.
  final String key;
  final String? uploadId;
  final String? thumbnailUrl, videoId, localPath;
  final String filename;
  final String title;
  final String sourcePath;
  final String status;
  final double progress;
  final int sizeBytes;
  final int bytesSent;
  final double bytesPerSecond;
  final bool byteProgressUnknown;
  final String? error;
  final String? stageLabel;
  final List<Map<String, dynamic>> stages;
  final bool isDevice;
  final bool canPause;
  final bool canResume;
  final bool canCancel;
  final bool canRetry;
  final bool requiresReselect;
  final bool deduplicated;

  /// Every chunk arrived; the server owns the remaining pipeline.
  final bool received;

  bool get active => const {
    'queued',
    'waiting_wifi',
    'offline',
    'system_interrupted',
    'waiting_system',
    'login_required',
    'preparing',
    'hashing',
    'creating',
    'checking-session',
    'uploading',
    'verifying',
    'receiving',
    'transferring',
    'indexing',
  }.contains(status);

  bool get failed => status == 'failed' || status == 'schedule_failed';

  bool get completed => const {'completed', 'cancelled'}.contains(status);

  /// Queue key of the local engine row, when this row is device-owned.
  String? get deviceKey => isDevice ? key.substring('device:'.length) : null;

  String get displayName => title.isNotEmpty ? title : filename;
}

/// Merged view of the device queue and the server task list.
List<UploadRow> mergeTransferRows({
  required List<DeviceUploadTask> deviceRows,
  required List<UploadTaskRecord> serverItems,
  required List<UploadTaskRecord> serverStatusItems,
  Set<String>? localUploadIds,
}) {
  final knownIds =
      localUploadIds ??
      deviceRows.map((t) => t.uploadId).whereType<String>().toSet();
  final serverById = <String, UploadTaskRecord>{};
  for (final record in [...serverStatusItems, ...serverItems]) {
    if (record.id.isEmpty || !knownIds.contains(record.id)) continue;
    serverById.putIfAbsent(record.id, () => record);
  }

  final rows = <UploadRow>[];
  final represented = <String>{};
  for (final task in deviceRows) {
    final uploadId = task.uploadId;
    final server = uploadId == null ? null : serverById[uploadId];
    // The local row stays authoritative while this device still owns the task:
    // it carries pause/cancel and finer progress than the server's chunk
    // counter.  Only the hand-off marker gives way to the server row.
    if (server != null && task.received) continue;
    if (uploadId != null && uploadId.isNotEmpty && server != null) {
      represented.add(uploadId);
    }
    rows.add(
      UploadRow(
        key: 'device:${task.key}',
        uploadId: uploadId,
        filename: task.filename,
        sourcePath: task.sourcePath,
        localPath: task.localPath.isNotEmpty ? task.localPath : task.sourcePath,
        thumbnailUrl: server?.thumbnailUrl,
        videoId: server?.videoId ?? task.videoId,
        deduplicated: task.deduplicated,
        status: task.status,
        progress: task.received ? 1 : task.progress,
        sizeBytes: task.sizeBytes,
        bytesSent: task.received ? task.sizeBytes : task.bytesSent,
        bytesPerSecond: task.bytesPerSecond,
        error: task.error,
        isDevice: true,
        received: task.received,
        stageLabel: task.deduplicated
            ? '已存在，已跳过上传'
            : task.received
            ? '已上传到 NAS，等待服务器转存'
            : null,
        canPause: task.canPause,
        canResume: task.canResume,
        canRetry: task.failed && task.canResume && !task.requiresReselect,
        requiresReselect: task.requiresReselect,
        canCancel: task.canCancel || (server?.canCancel ?? false),
      ),
    );
  }
  for (final record in serverById.values) {
    if (represented.contains(record.id)) continue;
    rows.add(
      UploadRow(
        key: 'server:${record.id}',
        thumbnailUrl: record.thumbnailUrl,
        videoId: record.videoId,
        uploadId: record.id,
        filename: record.filename,
        title: record.title,
        status: record.status,
        progress: record.progress,
        sizeBytes: record.status == 'completed'
            ? record.sizeBytes
            : record.transferTotalBytes ?? record.sizeBytes,
        bytesSent: record.status == 'completed'
            ? record.sizeBytes
            : record.transferDoneBytes ??
                  (record.receiving ? record.bytesReceived : 0),
        bytesPerSecond: record.transferSpeed ?? 0,
        byteProgressUnknown:
            !{'completed', 'failed', 'cancelled'}.contains(record.status) &&
            (record.transferPhase == 'external_copying' ||
                record.transferPhase == 'external_verifying'),
        error: record.error.isNotEmpty ? record.error : record.message,
        stageLabel: record.stageLabel.isNotEmpty ? record.stageLabel : null,
        stages: record.stages,
        canRetry: record.retryableOnServer,
        canCancel: record.canCancel,
        requiresReselect: record.requiresReupload,
        deduplicated: record.deduplicated,
      ),
    );
  }

  int rank(UploadRow row) {
    if (row.active || row.received) return 0;
    if (row.failed) return 1;
    if (row.status == 'paused') return 2;
    return 3;
  }

  final indexed = rows.indexed.toList()
    ..sort((left, right) {
      final byRank = rank(left.$2).compareTo(rank(right.$2));
      return byRank != 0 ? byRank : left.$1.compareTo(right.$1);
    });
  return [for (final entry in indexed) entry.$2];
}

class TransferFeedState {
  const TransferFeedState({
    this.uploads = const [],
    this.activeCount = 0,
    this.failedCount = 0,
    this.total = 0,
    this.loading = false,
    this.error,
    this.engineError,
  });

  final List<UploadRow> uploads;
  final int activeCount;
  final int failedCount;
  final int total;
  final bool loading;
  final String? error;
  final String? engineError;

  TransferFeedState copyWith({
    List<UploadRow>? uploads,
    int? activeCount,
    int? failedCount,
    int? total,
    bool? loading,
    String? error,
    bool clearError = false,
    String? engineError,
  }) => TransferFeedState(
    uploads: uploads ?? this.uploads,
    activeCount: activeCount ?? this.activeCount,
    failedCount: failedCount ?? this.failedCount,
    total: total ?? this.total,
    loading: loading ?? this.loading,
    error: clearError ? null : error ?? this.error,
    engineError: engineError ?? this.engineError,
  );
}

/// Owns the polling loop for the transfer centre.
///
/// Polls fast while something is moving, stops entirely when nothing is, and
/// refreshes immediately when the server pushes a job event over SSE.
class TransferFeedController extends StateNotifier<TransferFeedState> {
  TransferFeedController({
    required UploadApi Function() api,
    required List<DeviceUploadTask> Function() deviceTasks,
    required void Function(String uploadId) onHandedOff,
    String? Function()? engineError,
    this.localIds,
    this.visibleIds,
    this.localKeys,
    this.scopeKey,
    this.cachedItems,
    this.cacheItem,
    bool observeLifecycle = true,
    this.activeInterval = const Duration(seconds: 1),
    this.idleInterval = const Duration(seconds: 8),
  }) : _api = api,
       _deviceTasks = deviceTasks,
       _onHandedOff = onHandedOff,
       _engineError = engineError,
       super(const TransferFeedState(loading: true)) {
    if (observeLifecycle) {
      _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    }
  }

  final Future<Set<String>> Function()? localKeys;
  final String Function()? scopeKey;
  Set<String>? _localKeys;
  String _scope = '';
  String checkScope() {
    final current = scopeKey?.call() ?? 'default';
    if (current != _scope) {
      _scope = current;
      _items = [];
      _statusItems = [];
      _knownIds = {};
      _localKeys = localKeys == null ? null : <String>{};
      _acknowledged.clear();
      _deviceStructure = null;
      state = state.copyWith(
        uploads: const [],
        activeCount: 0,
        failedCount: 0,
        total: 0,
        clearError: true,
      );
    }
    return current;
  }

  final Future<List<String>> Function()? localIds;
  final Set<String> Function()? visibleIds;
  int _pollCursor = 0;
  final Future<List<Map<String, dynamic>>> Function()? cachedItems;
  final Future<void> Function(Map<String, dynamic>)? cacheItem;
  Set<String> _knownIds = {};
  final _acknowledged = <String>{};
  final UploadApi Function() _api;
  final List<DeviceUploadTask> Function() _deviceTasks;
  final void Function(String uploadId) _onHandedOff;
  final String? Function()? _engineError;
  final Duration activeInterval;
  final Duration idleInterval;

  AppLifecycleListener? _lifecycle;
  Timer? _timer;
  bool _refreshing = false;
  bool _queued = false;
  bool _foreground = true;
  List<UploadTaskRecord> _items = const [];
  List<UploadTaskRecord> _statusItems = const [];
  int _activeCount = 0;
  int _failedCount = 0;
  int _total = 0;

  @override
  void dispose() {
    _foreground = false;
    _queued = false;
    _timer?.cancel();
    _timer = null;
    _lifecycle?.dispose();
    super.dispose();
  }

  void start() {
    unawaited(refresh());
  }

  /// Called when the device engine reports new local progress.
  Object? _deviceStructure;
  void onDeviceChanged(List<DeviceUploadTask> tasks) {
    if (!mounted) return;
    checkScope();
    final structure = [
      for (final t in tasks)
        [
          t.key,
          t.filename,
          t.status,
          t.sizeBytes,
          t.uploadId,
          t.videoId,
          t.sourcePath,
          t.localPath,
          t.error,
          t.canResume,
          t.deduplicated,
        ],
    ];
    if (sameSnapshot(structure, _deviceStructure)) {
      final byKey = {for (final task in tasks) task.key: task};
      var changed = false;
      final rows = state.uploads.map((row) {
        final task = byKey[row.deviceKey];
        if (task == null ||
            (task.bytesSent == row.bytesSent &&
                task.bytesPerSecond == row.bytesPerSecond))
          return row;
        changed = true;
        return row.withProgress(task);
      }).toList();
      if (changed) state = state.copyWith(uploads: rows);
      return;
    }
    _deviceStructure = structure;
    if (localKeys != null) unawaited(refresh());
    _publish(tasks);
    _reschedule();
  }

  void refreshNow() => unawaited(refresh());

  Future<void> refresh() async {
    if (!mounted) return;
    if (_refreshing) {
      _queued = true;
      return;
    }
    _refreshing = true;
    final scope = checkScope();
    try {
      _localKeys = await localKeys?.call();
      if (!mounted) return;
      if (checkScope() != scope) {
        _queued = true;
        return;
      }
      final idsOnDevice = await localIds?.call();
      if (!mounted) return;
      _knownIds = {
        ...?idsOnDevice,
        ..._deviceTasks()
            .where((t) => _localKeys == null || _localKeys!.contains(t.key))
            .map((t) => t.uploadId)
            .whereType<String>(),
      };
      final cached = await cachedItems?.call() ?? [];
      if (!mounted) return;
      final byId = <String, UploadTaskRecord>{
        for (final value in cached)
          if (_knownIds.contains(value['id']))
            '${value['id']}': UploadTaskRecord.fromJson(value),
        for (final item in _items)
          if (_knownIds.contains(item.id)) item.id: item,
      };
      // Fetch only sessions proven to originate on this installation. Never list
      // the server's global transfers, including when local history is empty.
      final visible = visibleIds?.call();
      final candidates = _knownIds
          .where(
            (id) =>
                visible == null ||
                visible.contains(id) ||
                byId.containsKey(id) ||
                byId[id] == null,
          )
          .where(
            (id) =>
                byId[id] == null ||
                !{'completed', 'cancelled'}.contains(byId[id]!.status),
          )
          .toList();
      // Cached metadata appears before slow remote requests. Polling has a
      // bounded budget and rotates fairly through unfinished visible sessions.
      _items = byId.values.toList();
      _statusItems = _items;
      state = state.copyWith(loading: false);
      _publish(_deviceTasks());
      final start = candidates.isEmpty ? 0 : _pollCursor % candidates.length;
      final ids = [
        ...candidates.skip(start),
        ...candidates.take(start),
      ].take(16).toList();
      _pollCursor = start + ids.length;
      for (var offset = 0; offset < ids.length; offset += 4) {
        await Future.wait(
          ids.skip(offset).take(4).map((id) async {
            try {
              if (!mounted || checkScope() != scope) return;
              final item = await _api().uploadTask(id);
              if (!mounted || checkScope() != scope) return;
              byId[id] = item;
              await cacheItem?.call({
                'id': item.id,
                'filename': item.filename,
                'status': item.status,
                'progress': item.progress,
                'size_bytes': item.sizeBytes,
                'bytes_received': item.bytesReceived,
                'video_id': item.videoId,
                'thumbnail_url': item.thumbnailUrl,
                'title': item.title,
                'error': item.error,
                'message': item.message,
                'transfer_total_bytes': item.transferTotalBytes,
                'transfer_done_bytes': item.transferDoneBytes,
                'transfer_speed': item.transferSpeed,
                'stage_label': item.stageLabel,
                'stages': item.stages,
              });
            } catch (_) {
              /* Keep the last local snapshot while offline. */
            }
          }),
        );
      }
      if (!mounted) return;
      if (checkScope() != scope) {
        _queued = true;
        return;
      }
      _items = byId.values.toList();
      _statusItems = _items;
      final rows = _merged();
      _activeCount = rows.where((r) => r.active || r.received).length;
      _failedCount = rows.where((r) => r.failed).length;
      _total = rows.length;
      state = state.copyWith(
        uploads: rows,
        activeCount: _activeCount,
        failedCount: _failedCount,
        total: _total,
        loading: false,
        clearError: true,
        engineError: _engineError?.call(),
      );
    } on ApiException catch (error) {
      if (mounted) state = state.copyWith(loading: false, error: error.message);
    } on Object catch (error) {
      if (mounted) state = state.copyWith(loading: false, error: '$error');
    } finally {
      _refreshing = false;
      if (mounted && _queued) {
        _queued = false;
        unawaited(refresh());
      } else if (mounted) {
        _reschedule();
      }
    }
  }

  void _publish(List<DeviceUploadTask> tasks) {
    final rows = _merged();
    _activeCount = rows.where((r) => r.active || r.received).length;
    _failedCount = rows.where((r) => r.failed).length;
    _total = rows.length;
    state = state.copyWith(
      uploads: rows,
      activeCount: _activeCount,
      failedCount: _failedCount,
      total: _total,
      engineError: _engineError?.call(),
    );
  }

  List<UploadRow> _merged() {
    final devices = _deviceTasks()
        .where((t) => _localKeys == null || _localKeys!.contains(t.key))
        .toList();
    final rows = mergeTransferRows(
      deviceRows: devices,
      serverItems: _items,
      serverStatusItems: _statusItems,
      localUploadIds: {
        ..._knownIds,
        ...devices.map((t) => t.uploadId).whereType<String>(),
      },
    );
    // Hand-off markers are merged away above, so detect them from the source
    // device rows: the engine can then drop its in-memory copy.
    final mirroredIds = {
      ..._statusItems.map((r) => r.id),
      ..._items.map((r) => r.id),
    };
    for (final task in devices) {
      final uploadId = task.uploadId;
      if (uploadId == null || uploadId.isEmpty) continue;
      final mirrored = mirroredIds.contains(uploadId);
      if (mirrored && _acknowledged.add(uploadId)) _onHandedOff(uploadId);
    }
    final previous = {for (final row in state.uploads) row.key: row};
    return [
      for (final row in rows)
        if (previous[row.key] case final old?
            when sameSnapshot(old.structure, row.structure) &&
                old.progress == row.progress &&
                old.bytesSent == row.bytesSent &&
                old.bytesPerSecond == row.bytesPerSecond)
          old
        else
          row,
    ];
  }

  Duration? _scheduledInterval;

  void _reschedule() {
    if (!mounted) return;
    final interval =
        state.uploads.any(
          (row) => !row.isDevice && (row.active || row.received),
        )
        ? activeInterval
        : idleInterval;
    final busy = state.uploads.any((row) => row.active || row.received);
    if (_foreground &&
        busy &&
        _timer?.isActive == true &&
        _scheduledInterval == interval)
      return;
    _timer?.cancel();
    _timer = null;
    if (!_foreground) return;
    final serverBusy = state.uploads.any(
      (row) => !row.isDevice && (row.active || row.received),
    );
    final deviceBusy = state.uploads.any(
      (row) => row.isDevice && (row.active || row.received),
    );
    if (!serverBusy && !deviceBusy) return;
    // Local chunk progress arrives from the engine itself, so while only the
    // device queue is busy the server view can be polled far less often.
    _scheduledInterval = serverBusy ? activeInterval : idleInterval;
    _timer = Timer(_scheduledInterval!, () {
      _timer = null;
      unawaited(refresh());
    });
  }

  void _onLifecycle(AppLifecycleState value) {
    if (!mounted) return;
    switch (value) {
      case AppLifecycleState.paused:
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        _foreground = false;
        _timer?.cancel();
        _timer = null;
      case AppLifecycleState.resumed:
        _foreground = true;
        unawaited(refresh());
    }
  }
}

final transferFeedProvider =
    StateNotifierProvider<TransferFeedController, TransferFeedState>((ref) {
      final controller = TransferFeedController(
        api: () => ref.read(apiProvider),
        scopeKey: () =>
            '${ref.read(apiProvider).serverRoot}|admin|${ref.read(deviceUploadProvider.notifier).pageFilter}',
        localKeys: () => ref
            .read(offlineDatabaseProvider)
            .localTransferKeys(
              ref.read(apiProvider).serverRoot ?? '',
              'upload',
            ),
        localIds: () => ref
            .read(offlineDatabaseProvider)
            .localUploadIds(ref.read(apiProvider).serverRoot ?? ''),
        cachedItems: () => ref
            .read(offlineDatabaseProvider)
            .cachedClientUploads(
              ref.read(apiProvider).serverRoot ?? '',
              limit: ref.read(deviceUploadProvider.notifier).remote == null
                  ? null
                  : ref.read(deviceUploadProvider.notifier).pageLimit,
              filter: ref.read(deviceUploadProvider.notifier).pageFilter,
            ),
        visibleIds: () => ref
            .read(deviceUploadProvider)
            .map((t) => t.uploadId)
            .whereType<String>()
            .toSet(),
        cacheItem: (value) => ref
            .read(offlineDatabaseProvider)
            .cacheClientUpload(ref.read(apiProvider).serverRoot ?? '', value),
        deviceTasks: () => ref.read(deviceUploadProvider),
        onHandedOff: (uploadId) => ref
            .read(deviceUploadProvider.notifier)
            .acknowledgeHandedOff(uploadId),
        engineError: () => ref.read(deviceUploadProvider.notifier).engineError,
      );
      ref.listen<List<DeviceUploadTask>>(
        deviceUploadProvider,
        (_, next) => controller.onDeviceChanged(next),
      );
      // The server publishes job transitions over SSE; refresh at once instead
      // of waiting for the next poll.
      ref.listen<int>(eventRevisionProvider, (_, _) => controller.refreshNow());
      controller.start();
      return controller;
    });
