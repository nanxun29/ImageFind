import 'dart:async';
import 'update_coalescing.dart';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'api.dart';
import 'offline_database.dart';
import 'saf_documents.dart';
import 'state.dart';
import 'upload_api.dart';
import 'upload_cover_cache.dart';
import 'transfer_progress.dart';
import 'upload_store.dart';
import 'transfer_host.dart';

/// One file to queue, with its own target sub-directory.
///
/// A multi-select batch shares one directory; a folder upload gives every file
/// the sub-directory it had under the picked root.
class UploadCandidate {
  const UploadCandidate({
    required this.filename,
    this.file,
    this.sourcePath = '',
    this.relativePath = '',
    this.declaredSize,
  });

  /// A file picked through the platform picker (`null` for a staged document).
  final PlatformFile? file;

  /// Absolute path, or a `content://` document uri already inside the app.
  final String sourcePath;

  final String filename;
  final String relativePath;

  /// Size reported by the platform, when it already knows it.
  final int? declaredSize;

  factory UploadCandidate.fromFile(
    PlatformFile file, {
    String relativePath = '',
  }) => UploadCandidate(
    filename: file.name,
    file: file,
    sourcePath: file.path ?? '',
    relativePath: relativePath,
  );

  Future<int> length() async =>
      declaredSize ?? (file == null ? 0 : await file!.length());
}

/// Aggregate view of the batch queued by the most recent selection.
class UploadBatch {
  const UploadBatch({
    required this.id,
    required this.total,
    required this.uploaded,
    required this.failed,
    required this.cancelled,
    required this.pending,
    required this.bytesTotal,
    required this.bytesSent,
  });

  final String id;
  final int total;

  /// Handed off to the server: the upload itself is done.
  final int uploaded;
  final int failed;
  final int cancelled;
  final int pending;
  final int bytesTotal;
  final int bytesSent;

  double get progress =>
      bytesTotal <= 0 ? 0 : (bytesSent / bytesTotal).clamp(0.0, 1.0);

  bool get finished => uploaded + failed + cancelled >= total;

  bool get hasPending => pending > 0;

  bool get hasFailed => failed > 0;

  int get settled => uploaded + failed + cancelled;
}

/// Outcome of a folder import.
class FolderUploadResult {
  const FolderUploadResult({required this.total, required this.nested});

  final int total;

  /// How many videos came from a sub-directory.
  final int nested;

  bool get cancelled => total == 0;
}

/// Local status of a queued device upload.
class DeviceUploadTask {
  const DeviceUploadTask({
    required this.key,
    required this.filename,
    required this.sizeBytes,
    required this.bytesSent,
    required this.status,
    this.uploadId,
    this.videoId,
    this.error,
    this.sourcePath = '',
    this.deduplicated = false,
    this.localPath = '',
    this.bytesPerSecond = 0,
    this.canResume = false,
  });

  final String key;
  final String filename;
  final String sourcePath;
  final bool deduplicated;
  final String localPath;
  final int sizeBytes;
  final int bytesSent;
  final String status;
  final String? uploadId;
  final String? videoId;
  final String? error;
  final double bytesPerSecond;

  /// A user-paused or interrupted task the user may resume.
  final bool canResume;

  double get progress =>
      sizeBytes <= 0 ? 0 : (bytesSent / sizeBytes).clamp(0.0, 1.0);

  /// The engine currently owns this row (staging, sending or completing).
  bool get inFlight => const {
    'preparing',
    'hashing',
    'creating',
    'checking-session',
    'uploading',
    'verifying',
  }.contains(status);

  bool get failed => status == 'failed' || status == 'schedule_failed';

  bool get paused => status == 'paused';

  /// All chunks are in; the server owns the remaining pipeline.
  bool get received => status == 'received';

  bool get requiresReselect => failed && (error?.contains('重新选择') ?? false);

  /// Currently owned by the engine: pausing is meaningful.
  bool get canPause =>
      inFlight ||
      status == 'queued' ||
      status == 'offline' ||
      status == 'waiting_wifi' ||
      status == 'waiting_thermal' ||
      status == 'system_interrupted' ||
      status == 'waiting_system' ||
      status == 'login_required';

  bool get canCancel => canPause || paused || failed;

  String get displayName => filename;
}

/// One resident upload worker.
///
/// Chunks are sent sequentially (the server keeps one write lock per task and a
/// low-power NAS should not serve several receiving uploads at once), but every
/// request is retried with backoff, and the queue itself is durable so a killed
/// process resumes from the chunks the server already acknowledged.
class DeviceUploadController extends StateNotifier<List<DeviceUploadTask>> {
  DeviceUploadController(
    this._api,
    this._database, {
    bool observeLifecycle = true,
    this.workerMode = false,
    Future<void> Function(bool enabled)? wakeLock,
    int concurrency = defaultUploadConcurrency,
    DocumentStager? documents,
    this.remote,
    this.acquirePermit,
  }) : _wakeLock = wakeLock ?? _toggleWakelock,
       _concurrency = concurrency < 1 ? 1 : concurrency,
       super(const []) {
    _store = UploadStore(_database, documents: documents);
    if (remote != null) {
      _remoteSubscription = remote!.changes.stream.listen(_remoteChanged);
      _remotePoll = Timer.periodic(const Duration(seconds: 5), (_) {
        if (shouldClearSuspend(WidgetsBinding.instance.lifecycleState)) {
          unawaited(_reloadRows());
        }
      });
    }
    if (observeLifecycle && remote == null) {
      _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
      _observeConnectivity();
    }
  }

  final bool workerMode;
  final AndroidTransferHost? remote;
  final Future<void Function()> Function(UploadCancellationToken)?
  acquirePermit;
  StreamSubscription<Map<String, dynamic>>? _remoteSubscription;
  Timer? _remotePoll;
  Set<String>? eligibleKeys;
  bool get isAuthenticated => _authenticated;
  List<DeviceUploadTask> get tasks => state;
  Set<String> get runningKeys => Set.unmodifiable(_running);
  Future<void> refresh() => _reloadRows();
  int _refreshDeferrals = 0;
  bool _refreshDeferred = false;
  Future<T> deferRefresh<T>(Future<T> Function() work) async {
    _refreshDeferrals++;
    try {
      return await work();
    } finally {
      _refreshDeferrals--;
      if (_refreshDeferrals == 0 && _refreshDeferred) {
        _refreshDeferred = false;
        await _reloadRows();
      }
    }
  }

  Future<void> bulkCommands(List<Map<String, dynamic>> commands) async {
    if (remote == null || commands.isEmpty) return;
    final size =
        commands.any(
          (c) => {
            'cancel',
            'delete',
            'clearHistory',
            'clearServerHistory',
          }.contains(c['action']),
        )
        ? 16
        : 200;
    await deferRefresh(() async {
      _refreshDeferred = true;
      for (var offset = 0; offset < commands.length; offset += size) {
        await remote!.command(
          'bulk',
          extra: {'commands': commands.skip(offset).take(size).toList()},
        );
      }
      if (commands.any((c) => c['action'] == 'resume'))
        await remote!.schedule();
      _refreshDeferred = true;
    });
  }

  int pageLimit = 100;
  int _pageTotal = 0, _historyTotal = 0;
  String pageFilter = 'all';
  bool get hasMoreTasks =>
      remote != null && (_pageTotal > pageLimit || _historyTotal > pageLimit);
  Future<void> loadMoreTasks() async {
    pageLimit += 100;
    await _reloadRows();
  }

  Future<void> loadAllTasks() async {
    pageLimit = 1 << 30;
    await _reloadRows();
  }

  Future<void> setTaskFilter(String filter) async {
    if (remote == null || pageFilter == filter) return;
    pageFilter = filter;
    pageLimit = 100;
    await _reloadRows();
  }

  void dispatch() => _pump();

  Object? _lastRemoteTasks;
  Object? _lastRemoteStructure;

  void _remoteChanged(Map<String, dynamic> snapshot) {
    if (_refreshDeferrals > 0) {
      _refreshDeferred = true;
      return;
    }
    final tasks = snapshot['uploads'];
    if (!mounted || tasks is! List) return;
    final revision = [snapshot['epoch'], snapshot['taskRevision']];
    if (!sameSnapshot(revision, _lastRemoteStructure)) {
      _lastRemoteStructure = revision;
      unawaited(_reloadRows());
    }
    if (sameSnapshot(tasks, _lastRemoteTasks)) return;
    _lastRemoteTasks = tasks;
    final liveKeys = tasks.whereType<Map>().map((r) => '${r['key']}').toSet();
    state = [
      ...state.where((t) => !liveKeys.contains(t.key)),
      for (final raw in tasks)
        if (raw is Map)
          DeviceUploadTask(
            key: '${raw['key']}',
            filename: '${raw['filename']}',
            sizeBytes: (raw['sizeBytes'] as num?)?.toInt() ?? 0,
            bytesSent: (raw['bytesSent'] as num?)?.toInt() ?? 0,
            status: '${raw['status']}',
            uploadId: raw['uploadId'] as String?,
            videoId: raw['videoId'] as String?,
            sourcePath: '${raw['sourcePath'] ?? ''}',
            localPath: '${raw['localPath'] ?? ''}',
            error: raw['error'] as String?,
            deduplicated: raw['deduplicated'] == true,
            bytesPerSecond: (raw['bytesPerSecond'] as num?)?.toDouble() ?? 0,
            canResume: raw['canResume'] == true,
          ),
    ];
  }

  void _observeConnectivity() {
    final connectivity = Connectivity();
    void changed(List<ConnectivityResult> values) {
      unawaited(
        setConnectivity(
          values.any((value) => value != ConnectivityResult.none),
        ),
      );
    }

    _connectivity = connectivity.onConnectivityChanged.listen(
      changed,
      onError: (Object _) {},
    );
    unawaited(
      connectivity.checkConnectivity().then(changed).catchError((Object _) {}),
    );
  }

  /// Offline waits retain staged payloads and confirmed chunks without using
  /// the network retry budget. Platform signals also restart the queue.
  Future<void> setConnectivity(bool online) async {
    if (!mounted) return;
    _online = online;
    if (!online) {
      for (final runtime in _runtime.values) {
        runtime.networkInterrupted = true;
        runtime.token.cancel();
      }
      for (final row in await _store.queue()) {
        if (row.status == 'queued' && !_running.contains(row.key))
          await _store.patch(row.key, status: 'offline', error: '等待联网');
      }
    } else {
      for (final row in await _store.queue()) {
        if (row.status == 'offline' ||
            row.status == 'waiting_wifi' ||
            row.status == 'waiting_thermal' ||
            row.status == 'system_interrupted' ||
            row.status == 'waiting_system' ||
            row.status == 'schedule_failed' ||
            row.status == 'login_required' ||
            row.status == 'cancelled')
          await _store.patch(row.key, status: 'queued', clearError: true);
      }
    }
    await _reloadRows();
    _pump();
  }

  /// Files uploaded in parallel by default.
  ///
  /// Two keeps a batch of phone-sized clips moving without letting a batch of
  /// multi-GB films collide on the NAS disk or eat the whole staging quota,
  /// which is reserved per active task at creation time.
  static const int defaultUploadConcurrency = 2;

  final UploadApi _api;
  final OfflineDatabase _database;
  final Future<void> Function(bool enabled) _wakeLock;
  final int _concurrency;
  late final UploadStore _store;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _online = true;

  final Map<String, _Runtime> _runtime = {};
  final Map<String, PlatformFile> _pendingFiles = {};
  final Map<String, DeviceUploadTask> _received = {};

  /// Keys of the workers currently running.
  final Set<String> _running = {};

  /// Members of the most recent batch, in the order they were queued.
  final List<String> _batchKeys = [];
  final Map<String, int> _batchSizes = {};

  /// Terminal result per batch member, so a finished file keeps its place in
  /// the summary after its queue row is released.
  final Map<String, String> _batchOutcome = {};
  String? _batchId;

  List<UploadEntry> _rows = const [];
  Map<String, UploadEntry> _rowsByKey = {};
  Timer? _heartbeat;
  bool _suspended = false;
  bool _authenticated = false;
  DateTime _lastEmit = DateTime.fromMillisecondsSinceEpoch(0);
  bool _wakeLockOn = false;

  static Future<void> _toggleWakelock(bool enabled) async {
    try {
      await WakelockPlus.toggle(enable: enabled);
    } catch (_) {
      // Desktop/test hosts have no wakelock plugin; keep-screen-on is advisory.
    }
  }

  /// Progress diagnostics; visible through `adb logcat -s flutter`.
  static void _log(String message) => debugPrint('[if-upload] $message');

  /// Starts (or restarts) the queue after the session becomes usable.
  void onAuthenticated() {
    if (remote != null) {
      unawaited(remote!.bind(_api as ImageFindApi).then((_) => _reloadRows()));
      return;
    }
    _authenticated = true;
    _suspended = false;
    _startHeartbeat();
    // Warm the folder-upload capability so opening the add sheet never waits.
    unawaited(_store.documentsSupported());
    unawaited(bootstrap());
  }

  void onSessionLost() {
    if (remote != null) {
      unawaited(remote!.command('sessionLost'));
      return;
    }
    _authenticated = false;
    _suspendRunning();
  }

  /// Reconnects the durable queue: sweeps orphan payloads, flags rows whose
  /// source disappeared, then drains whatever is still resumable.
  Future<void> bootstrap() async {
    if (!_authenticated) return;
    try {
      await _store.sweepOrphans();
      await _store.recoverStaged();
      await _store.pruneStalePayloads();
      for (final row in await _store.resumable()) {
        if (row.status == 'paused') continue;
        if (row.localPath.isNotEmpty && await _store.payloadIntact(row))
          continue;
        // A pick that is still in this process's memory can be staged again
        // even when the platform handed back no path at all.
        if (_pendingFiles.containsKey(row.key)) continue;
        final sourceAvailable =
            row.sourcePath.startsWith('content://') ||
            (row.sourcePath.isNotEmpty && await File(row.sourcePath).exists());
        if (sourceAvailable) {
          await _store.patch(row.key, localPath: '');
          continue;
        }
        await _store.patch(
          row.key,
          localPath: '',
          status: 'failed',
          error: uploadReselectMessage,
        );
      }
      await _reloadRows();
      _pump();
    } on Object catch (error) {
      _noteEngineError(error);
    }
  }

  /// Queues picked files.  Returns as soon as the rows exist so the transfer
  /// list shows every selected video immediately, before any copying.
  Future<void> enqueue(
    List<PlatformFile> files, {
    required String sourceId,
    String relativePath = '',
    String conflict = 'rename',
  }) => enqueueCandidates(
    [
      for (final file in files)
        UploadCandidate.fromFile(file, relativePath: relativePath),
    ],
    sourceId: sourceId,
    conflict: conflict,
  );

  /// Queues files that each carry their own target sub-directory.
  ///
  /// A folder upload maps the picked directory tree onto the server's
  /// `relative_path`, which becomes collections and chapters server-side.
  Future<void> enqueueCandidates(
    List<UploadCandidate> candidates, {
    required String sourceId,
    String conflict = 'rename',
    Map<String, dynamic> target = const {},
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (candidates.isEmpty) return;
    if (remote != null) await remote!.initialize();
    final skipped = <String>[];
    final keys = <String>[];
    final sizes = <String, int>{};
    for (var offset = 0; offset < candidates.length; offset += 200) {
      if (isCancelled?.call() == true) break;
      final progressItems = <Map<String, dynamic>>[];
      await _database.transaction(() async {
        for (final candidate in candidates.skip(offset).take(200)) {
          if (isCancelled?.call() == true) break;
          onProgress?.call(keys.length, candidates.length);
          int size;
          try {
            size = await candidate.length();
          } catch (error) {
            final key = UploadStore.newKey();
            await _store.saveTarget(key, target);
            await _store.save(
              UploadEntriesCompanion.insert(
                key: key,
                sourceId: sourceId,
                filename: candidate.filename,
                sizeBytes: 0,
                sourcePath: Value(candidate.sourcePath),
                status: const Value('failed'),
                error: Value('来源读取失败：${_describe(error)}'),
              ),
            );
            if (remote != null) {
              await _database.bindTransfer(
                'upload',
                key,
                (_api as ImageFindApi).serverRoot!,
                cellular: remote!.defaultCellular,
              );
            }
            keys.add(key);
            sizes[key] = 0;
            continue;
          }
          final isDocument = candidate.sourcePath.startsWith('content://');
          // SAF may not report a size for a provider-backed document; the real size
          // is known once it is copied into staging.
          if (size <= 0 && !isDocument) {
            skipped.add(candidate.filename);
            continue;
          }
          final key = UploadStore.newKey();
          await _store.saveTarget(key, target);
          if (remote != null) {
            await _database.bindTransfer(
              'upload',
              key,
              (_api as ImageFindApi).serverRoot!,
              cellular: remote!.defaultCellular,
            );
          }
          if (candidate.file case final file?) _pendingFiles[key] = file;
          if (_api is ImageFindApi && _api.serverRoot != null) {
            progressItems.add({
              'task_key': key,
              'size': size,
              'done': 0,
              'status': 'queued',
            });
          }
          await _store.save(
            UploadEntriesCompanion.insert(
              key: key,
              sourceId: sourceId,
              filename: candidate.filename,
              sizeBytes: size,
              sourcePath: Value(candidate.sourcePath),
              conflict: Value(conflict),
              relativePath: Value(candidate.relativePath),
              status: const Value('queued'),
            ),
          );
          if (remote != null &&
              candidate.sourcePath.isEmpty &&
              candidate.file != null) {
            final staged = await _store.adoptFile(
              key: key,
              file: candidate.file!,
            );
            await _store.patch(
              key,
              localPath: staged.path,
              sizeBytes: staged.sizeBytes,
            );
            _pendingFiles.remove(key);
          }
          keys.add(key);
          sizes[key] = candidate.declaredSize ?? size;
        }
        if (_api is ImageFindApi &&
            _api.serverRoot != null &&
            progressItems.isNotEmpty)
          await _database.syncProgressBatch(
            _api.serverRoot!,
            'upload',
            progressItems,
          );
      });
      onProgress?.call(keys.length, candidates.length);
      await Future<void>.delayed(Duration.zero);
    }
    await _reloadRows();
    if (keys.isNotEmpty) {
      _batchId = '${DateTime.now().microsecondsSinceEpoch}';
      _batchKeys
        ..clear()
        ..addAll(keys);
      _batchSizes
        ..clear()
        ..addAll(sizes);
      _batchOutcome.clear();
    }
    if (remote != null) await remote!.schedule();
    _pump();
    if (skipped.isNotEmpty && skipped.length == candidates.length) {
      throw ApiException('无法读取 ${skipped.first}，请重新选择。');
    }
  }

  Future<void> pause(String key) async {
    if (remote != null) {
      await remote!.command('pause', kind: 'upload', key: key);
      await _reloadRows();
      return;
    }
    final runtime = _runtime[key];
    runtime?.userPaused = true;
    runtime?.token.cancel();
    if (runtime == null) {
      await _store.patch(key, status: 'paused');
      await _reloadRows();
    }
  }

  Future<void> pauseAndWait(String key) async {
    final finished = _runtime[key]?.finished.future;
    await pause(key);
    if (finished != null) await finished;
  }

  Future<void> resume(String key) async {
    if (remote != null) {
      await remote!.command('resume', kind: 'upload', key: key);
      await remote!.schedule();
      await _reloadRows();
      return;
    }
    final runtime = _runtime[key];
    runtime?.userPaused = false;
    await _store.patch(key, status: 'queued', clearError: true);
    await _reloadRows();
    _pump();
  }

  // -------------------------------------------------------------------------
  // Batch view and controls
  // -------------------------------------------------------------------------

  /// Aggregate of the most recent selection, or `null` when nothing was queued
  /// in this run of the app.
  UploadBatch? get batch {
    if (_batchKeys.isEmpty) return null;
    var uploaded = 0;
    var failed = 0;
    var cancelled = 0;
    var pending = 0;
    var bytesTotal = 0;
    var bytesSent = 0;
    final byKey = _rowsByKey;
    for (final key in _batchKeys) {
      final size = _batchSizes[key] ?? 0;
      bytesTotal += size;
      switch (_batchOutcome[key]) {
        case 'uploaded':
          uploaded++;
          bytesSent += size;
          continue;
        case 'failed':
          failed++;
          continue;
        case 'cancelled':
          cancelled++;
          continue;
      }
      final row = byKey[key];
      if (row == null) {
        // Released by a hand-off whose outcome was not recorded yet.
        uploaded++;
        bytesSent += size;
        continue;
      }
      bytesSent += _runtime[key]?.sent ?? row.bytesSent;
      if (row.status == 'failed') {
        failed++;
      } else {
        pending++;
      }
    }
    return UploadBatch(
      id: _batchId ?? '',
      total: _batchKeys.length,
      uploaded: uploaded,
      failed: failed,
      cancelled: cancelled,
      pending: pending,
      bytesTotal: bytesTotal,
      bytesSent: bytesSent,
    );
  }

  /// Drops the finished batch summary from the transfer list.
  void clearBatch() {
    _batchKeys.clear();
    _batchSizes.clear();
    _batchOutcome.clear();
    _batchId = null;
    _emit();
  }

  void _recordBatchOutcome(String key, String outcome) {
    if (_batchSizes.containsKey(key)) _batchOutcome[key] = outcome;
  }

  /// Pauses every still-pending member of the batch.
  Future<void> pauseBatch() async {
    for (final key in await _batchRowKeys(
      (row) => row.status != 'failed' && row.status != 'paused',
    )) {
      await pause(key);
    }
    await _reloadRows();
  }

  /// Re-queues the failed members so they can be attempted again.
  Future<void> resumeFailedBatch() async {
    for (final key in await _batchRowKeys((row) => row.status == 'failed')) {
      await resume(key);
    }
    await _reloadRows();
  }

  /// Stops the whole batch and frees both the staged copies and the server
  /// staging space.  Server calls run in parallel so ten tasks do not multiply
  /// the timeout.
  Future<void> cancelBatch({bool discard = true}) async {
    final keys = await _batchRowKeys((_) => true);
    final failures = <String>[];
    await Future.wait([
      for (final key in keys)
        cancel(key, discard: discard).catchError((Object error) {
          failures.add(_describe(error));
        }),
    ]);
    if (failures.isNotEmpty) throw ApiException(failures.first);
  }

  /// Batch members that still have a queue row matching [test].
  Future<List<String>> _batchRowKeys(
    bool Function(UploadEntry row) test,
  ) async {
    if (_batchKeys.isEmpty) return const [];
    final rows = await _store.queue();
    final batchKeys = _batchKeys.toSet();
    return [
      for (final row in rows)
        if (batchKeys.contains(row.key) && test(row)) row.key,
    ];
  }

  /// Picks a folder on the device and queues every video under it.
  ///
  /// Sub-directories are preserved in `relative_path`, which the server maps to
  /// collections and chapters, so a folder import keeps its shape.
  Future<FolderUploadResult> enqueueFolder({
    required String sourceId,
    String conflict = 'rename',
    void Function(String)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!await _store.documentsSupported()) {
      throw const ApiException('当前平台暂不支持整文件夹上传，请改用多选文件。');
    }
    final tree = await _store.pickDirectory();
    if (tree == null || tree.isEmpty) {
      return const FolderUploadResult(total: 0, nested: 0);
    }
    final videos = await _store.listFolderVideos(
      tree,
      onProgress: (n) => onProgress?.call('已读取 $n 个媒体'),
      isCancelled: isCancelled,
    );
    if (isCancelled?.call() == true)
      return const FolderUploadResult(total: 0, nested: 0);
    if (videos.isEmpty) {
      throw const ApiException('这个文件夹里没有可上传的视频。');
    }
    await enqueueCandidates(
      [
        for (final video in videos)
          UploadCandidate(
            filename: video.name,
            sourcePath: video.uri,
            declaredSize: video.sizeBytes,
            relativePath: video.relativePath,
          ),
      ],
      sourceId: sourceId,
      conflict: conflict,
      onProgress: (n, total) =>
          onProgress?.call('已加入 $n / $total 项，取消后保留已加入的任务'),
      isCancelled: isCancelled,
    );
    if (isCancelled?.call() == true)
      return const FolderUploadResult(total: 0, nested: 0);
    return FolderUploadResult(
      total: videos.length,
      nested: videos.where((video) => video.relativePath.isNotEmpty).length,
    );
  }

  /// Whether whole-folder upload is available on this platform.
  Future<bool> documentsSupported() => _store.documentsSupported();

  /// Stops a task and, by default, releases the server-side staging space.
  Future<void> cancel(String key, {bool discard = true}) async {
    if (remote != null) {
      await remote!.command(
        'cancel',
        kind: 'upload',
        key: key,
        extra: {'discard': discard},
      );
      await _reloadRows();
      return;
    }
    final row = await _store.row(key);
    final runtime = _runtime[key];
    runtime?.userPaused = true;
    runtime?.token.cancel();
    ApiException? serverError;
    final uploadId = row?.uploadId;
    if (discard && uploadId != null && uploadId.isNotEmpty) {
      try {
        // Never let an unreachable server block discarding the local copy: the
        // user asked for it to stop, and the staging space must be freed.
        await _api.cancelUpload(uploadId).timeout(const Duration(seconds: 15));
      } on ApiException catch (error) {
        // A committed transfer cannot be cancelled; the file is already safe.
        serverError = error;
      } on TimeoutException {
        _log('cancel $uploadId timed out; cleaning up locally anyway');
      }
    }
    // Let the worker drop its file handle before the payload is unlinked.
    if (runtime != null) {
      await runtime.finished.future;
    }
    await _store.release(key);
    await _database.removeTransfer('upload', key);
    _recordBatchOutcome(key, 'cancelled');
    _received.remove(key);
    _pendingFiles.remove(key);
    _runtime.remove(key);
    await _reloadRows();
    if (serverError != null) throw serverError;
  }

  Future<void> clearHistory(String key) async {
    if (remote != null) {
      await remote!.command('clearHistory', kind: 'upload', key: key);
      await _reloadRows();
      return;
    }
    final row = await _store.row(key);
    if (row != null &&
        !{'completed', 'failed', 'cancelled'}.contains(row.status)) {
      throw const ApiException('只能清理已结束的任务记录');
    }
    await _store.release(key);
    await _database.removeTransfer('upload', key);
    await _database.removeProgress('upload', key);
    _received.remove(key);
    _pendingFiles.remove(key);
    _runtime.remove(key);
    await _reloadRows();
  }

  /// Replaces an unusable payload with a freshly picked file.
  Future<List<String>> reselectFiles(List<PlatformFile> files) async {
    final rows = await _store.queue();
    final errors = <String>[];
    for (final file in files) {
      try {
        final size = await file.length();
        final matches = rows
            .where(
              (row) =>
                  row.status == 'failed' &&
                  row.filename == file.name &&
                  row.sizeBytes == size,
            )
            .toList();
        if (matches.length != 1) {
          errors.add(
            '${file.name}：${matches.isEmpty ? "没有匹配任务" : "多个同名任务，请单独重新选择"}',
          );
          continue;
        }
        await reselect(matches.single.key, file);
      } on Object catch (error) {
        errors.add('${file.name}：$error');
      }
    }
    return errors;
  }

  Future<void> reselect(String key, PlatformFile file) async {
    if (remote != null)
      await remote!.command('pause', kind: 'upload', key: key);
    final original = await _store.row(key);
    if (original == null) throw const ApiException('上传任务不存在。');
    final size = await file.length();
    if (size <= 0) throw const ApiException('无法读取所选视频，请重新选择。');
    if (size != original.sizeBytes || file.name != original.filename)
      throw const ApiException('所选文件与原文件不一致，请选择同一个文件。');
    final expected = await _store.contentHash(key);
    if (expected != null) {
      final temporaryKey =
          '$key-reselect-${DateTime.now().microsecondsSinceEpoch}';
      try {
        final temporary = await _store.adoptFile(key: temporaryKey, file: file);
        final digest = await hashUploadFile(temporary.path);
        if (digest != expected) throw const ApiException('所选文件的内容与原文件不一致。');
        final adopted = await _store.adoptPath(
          key: key,
          sourcePath: temporary.path,
          filename: file.name,
        );
        await _store.patch(
          key,
          localPath: adopted.path,
          sizeBytes: size,
          status: 'queued',
          clearError: true,
        );
        await _reloadRows();
        if (remote != null) await resume(key);
        _pump();
        return;
      } finally {
        await _store.discardPayload(temporaryKey);
      }
    }
    // Legacy tasks without a trusted local digest cannot safely append a
    // reselected file to old chunks. Start a fresh session instead.
    if (original.uploadId != null) {
      await _api.cancelUpload(original.uploadId!);
      await _store.patch(key, clearUploadId: true, received: const {});
    }
    _pendingFiles[key] = file;
    await _store.patch(
      key,
      localPath: '',
      sourcePath: file.path ?? '',
      sizeBytes: size,
      status: 'queued',
      clearError: true,
    );
    if (remote != null && file.path == null) {
      final adopted = await _store.adoptFile(key: key, file: file);
      await _store.patch(key, localPath: adopted.path);
      _pendingFiles.remove(key);
    }
    await _reloadRows();
    if (remote != null) await resume(key);
    _pump();
  }

  Future<void> retryServerTask(String uploadId) => _api.retryUpload(uploadId);

  Future<void> discardServerTask(String uploadId) =>
      _api.discardUploadRecovery(uploadId);

  Future<void> cancelServerTask(String uploadId) => _api.cancelUpload(uploadId);

  /// Drops the in-memory row for a task the server already reports.
  void acknowledgeHandedOff(String uploadId) {
    _received.removeWhere((_, task) => task.uploadId == uploadId);
  }

  @override
  void dispose() {
    _remotePoll?.cancel();
    unawaited(_remoteSubscription?.cancel());
    _heartbeat?.cancel();
    unawaited(_connectivity?.cancel());
    _lifecycle?.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Worker
  // -------------------------------------------------------------------------

  // -------------------------------------------------------------------------
  // Worker pool
  // -------------------------------------------------------------------------

  /// Starts as many workers as the concurrency budget allows.
  ///
  /// Runs are independent: each owns its row, its cancellation token and its
  /// retry state, so a batch advances by [defaultUploadConcurrency] files at a
  /// time and a stalled file cannot hold the rest of the batch hostage.
  void _pump() {
    if (_refreshDeferrals > 0) return;
    if (!_authenticated || _suspended || !_online) return;
    var started = false;
    while (_running.length < _concurrency) {
      final next = _nextRow();
      if (next == null) break;
      _running.add(next.key);
      started = true;
      unawaited(_runWorker(next));
    }
    if (started) unawaited(_setWakeLock(true));
  }

  Future<void> _runWorker(UploadEntry entry) async {
    final runtime = _Runtime(token: UploadCancellationToken());
    _runtime[entry.key] = runtime;
    runtime.token.onCancel(() {
      if (entry.sourcePath.startsWith("content://"))
        unawaited(_store.cancelStage(entry.key));
    });
    _log(
      'run ${entry.key} status=${entry.status} ${entry.sizeBytes}B '
      '(${_running.length}/$_concurrency active)',
    );
    void Function()? releasePermit;
    try {
      releasePermit = await acquirePermit?.call(runtime.token);
      await _runWithDocumentRecovery(entry, runtime);
    } on UploadPaused {
      if ((!_online || runtime.networkInterrupted) && !runtime.userPaused) {
        await _store.patch(
          entry.key,
          status: _online ? 'queued' : 'offline',
          error: _online ? null : '等待联网，已保留确认分块',
        );
      } else if (!_suspended && !runtime.userPaused) {
        await _fail(entry.key, const ApiException('传输已暂停，可继续上传。'));
      } else if (runtime.userPaused) {
        await _store.patch(entry.key, status: 'paused');
      }
    } on Object catch (error) {
      if (_isAuthError(error)) {
        // Keep the row resumable: re-authenticating restarts the queue.
        await _store.patch(
          entry.key,
          status: 'queued',
          error: _describe(error),
        );
        _authenticated = false;
      } else {
        await _fail(entry.key, error);
      }
    } finally {
      releasePermit?.call();
      _running.remove(entry.key);
      _runtime.remove(entry.key);
      runtime.markFinished();
      await _reloadRows();
      if (_running.isEmpty) await _setWakeLock(false);
      _pump();
    }
  }

  UploadEntry? _nextRow() {
    for (final row in _rows) {
      if (_running.contains(row.key)) continue;
      if (eligibleKeys != null && !eligibleKeys!.contains(row.key)) continue;
      if (row.status == 'paused' ||
          row.status == 'failed' ||
          row.status == 'offline')
        continue;
      if (row.status == 'received') continue;
      return row;
    }
    return null;
  }

  Future<void> _runWithDocumentRecovery(
    UploadEntry entry,
    _Runtime runtime,
  ) async {
    try {
      await _run(entry, runtime);
    } on FileSystemException catch (error) {
      final row = await _store.row(entry.key);
      if (row == null ||
          (!row.localPath.startsWith('content://') &&
              !row.sourcePath.startsWith('content://')))
        rethrow;
      if (runtime.userPaused || _suspended || !_online)
        throw const UploadPaused();
      // A provider may allow open/seek but fail midway through a read. Retry
      // once through ContentResolver's stream, after _run has closed its handles.
      _log('direct document read failed; staging ${row.filename}: $error');
      forgetHashSessions(row.key);
      await _store.patch(row.key, status: 'preparing', clearError: true);
      runtime.retryNote = '直接读取失败，正在创建上传副本';
      await _reloadRows();
      StagedUpload staged;
      try {
        staged = await _store.adoptDocument(
          key: row.key,
          uri: row.sourcePath.startsWith('content://')
              ? row.sourcePath
              : row.localPath,
          filename: row.filename,
          allowDirect: false,
          expectedSize: row.sizeBytes,
        );
      } catch (_) {
        if (runtime.userPaused || _suspended || !_online)
          throw const UploadPaused();
        rethrow;
      }
      await _store.patch(row.key, localPath: staged.path, clearError: true);
      runtime.retryNote = null;
      if (runtime.userPaused || _suspended || !_online)
        throw const UploadPaused();
      // Recompute and compare any previous digest before reusing server chunks.
      // No recursion: a bad staging copy must fail instead of looping forever.
      await _run((await _store.row(row.key))!, runtime);
    }
  }

  Future<void> _run(UploadEntry entry, _Runtime runtime) async {
    final key = entry.key;
    final persisted = await _store.row(entry.key);
    if (persisted == null) return;
    var row = persisted;
    if (_api is ImageFindApi && _api.serverRoot != null)
      await UploadCoverCache.capture(
        _api.serverRoot!,
        key,
        entry.localPath.isNotEmpty ? entry.localPath : entry.sourcePath,
      );

    if (row.uploadId?.isNotEmpty == true) {
      try {
        final existing = await _retrying(
          key,
          runtime,
          'task-lookup',
          () => _api.uploadTask(row.uploadId!),
        );
        if (existing.handedOff) {
          await _handOff(row, existing);
          return;
        }
      } on UploadTaskGone {
        /* A new task will be created below. */
      }
    }

    // 1. Stage the payload inside the app sandbox.
    var intact = row.localPath.isNotEmpty && await _store.payloadIntact(row);
    if (!intact) {
      await _store.patch(key, status: 'preparing', clearError: true);
      await _reloadRows();
      final adopted = await _adopt(row, runtime);
      await _store.patch(
        key,
        localPath: adopted.path,
        sizeBytes: adopted.sizeBytes,
        status: 'queued',
        clearError: true,
      );
      row = (await _store.row(key))!;
    }
    // Staging progress must not leak into the send progress: without this the
    // bar sat at 100% for the whole first chunk.
    runtime.sent = 0;
    _emitProgress(key, runtime);
    if (runtime.userPaused || _suspended || !_online)
      throw const UploadPaused();

    final source = await _store.openReadable(row.localPath);
    try {
      // 2. Find or create the server-side task.
      final record = await _ensureServerTask(row, runtime, source.path);
      if (record == null) return;

      // 3. Send every missing chunk, then ask the server to complete.
      var missingPass = 0;
      while (true) {
        await _store.patch(key, status: 'uploading', clearError: true);
        await _reloadRows();
        final current = missingPass == 0
            ? record
            : await _retrying(
                key,
                runtime,
                'task-lookup',
                () => _api.uploadTask(record.id),
              );
        await _sendPending(
          row.copyWith(localPath: source.path),
          current,
          runtime,
        );
        if (runtime.userPaused || _suspended || !_online)
          throw const UploadPaused();

        await _store.patch(key, status: 'verifying');
        await _reloadRows();
        final result = await _retrying(
          key,
          runtime,
          'complete',
          () => _api.completeUpload(record.id),
        );
        final missing = _intList(result['missing_chunks']);
        if (missing.isEmpty) break;
        missingPass++;
        if (missingPass >= 3) {
          throw ApiException('仍有 ${missing.length} 个分块未上传成功，请重试。');
        }
      }

      await _linkCover(row, record.id);
      await _store.release(key, completed: true);
      _pendingFiles.remove(key);
      _recordBatchOutcome(key, 'uploaded');
      _received[key] = DeviceUploadTask(
        key: key,
        uploadId: record.id,
        filename: row.filename,
        sizeBytes: row.sizeBytes,
        bytesSent: row.sizeBytes,
        status: 'received',
        sourcePath: row.sourcePath,
        deduplicated: record.deduplicated,
        videoId: record.videoId,
      );
    } finally {
      await source.close();
    }
  }

  /// Resolves the server task for [row]: returns the receiving record to append
  /// chunks to, or `null` when the server already owns the whole file.
  Future<UploadTaskRecord?> _ensureServerTask(
    UploadEntry row,
    _Runtime runtime,
    String readablePath,
  ) async {
    final uploadId = row.uploadId;
    if (uploadId != null && uploadId.isNotEmpty) {
      await _store.patch(row.key, status: 'checking-session');
      await _reloadRows();
      try {
        final record = await _retrying(
          row.key,
          runtime,
          'task-lookup',
          () => _api.uploadTask(uploadId),
        );
        if (record.handedOff) {
          await _handOff(row, record);
          return null;
        }
        if (record.receiving) {
          final expected = await _store.contentHash(row.key);
          if (expected != null &&
              await _store.reusableContentHash(row.key, row.localPath) ==
                  null) {
            final fingerprint = await _store.payloadFingerprint(row.localPath);
            final actual = await hashUploadFile(
              Platform.isAndroid ? row.localPath : readablePath,
              expectedSize: row.sizeBytes,
              cacheKey: '${row.key}:$fingerprint',
              isCancelled: () => runtime.userPaused || _suspended || !_online,
            );
            if (actual != expected ||
                fingerprint != await _store.payloadFingerprint(row.localPath))
              throw const ApiException('原文件内容已变化，请重新选择原文件。');
            await _store.rememberContentHash(
              row.key,
              actual,
              fingerprint: fingerprint,
            );
          }
          await _rememberServer(row, record);
          return record;
        }
        if (record.retryableOnServer) {
          // Every chunk already arrived; only the transfer needs a retry.
          await _retrying(
            row.key,
            runtime,
            'task-retry',
            () => _api.retryUpload(uploadId),
          );
          await _handOff(row, record);
          return null;
        }
        await _store.patch(row.key, clearUploadId: true, received: const {});
      } on UploadTaskGone {
        await _store.patch(row.key, clearUploadId: true, received: const {});
      }
    }
    final fingerprint = await _store.payloadFingerprint(row.localPath);
    var digest = await _store.reusableContentHash(row.key, row.localPath);
    if (digest == null) {
      await _store.patch(row.key, status: 'hashing', clearError: true);
      await _reloadRows();
      digest = await hashUploadFile(
        Platform.isAndroid ? row.localPath : readablePath,
        expectedSize: row.sizeBytes,
        cacheKey: '${row.key}:$fingerprint',
        isCancelled: () => runtime.userPaused || _suspended || !_online,
        onProgress: (progress) {
          runtime.retryNote = '计算文件指纹 ${(progress * 100).round()}%';
          _emitProgress(row.key, runtime);
        },
      );
      if (fingerprint != await _store.payloadFingerprint(row.localPath))
        throw const ApiException('原文件内容已变化，请重新选择原文件。');
      final expected = await _store.contentHash(row.key);
      if (expected != null && expected != digest)
        throw const ApiException('原文件内容已变化，请重新选择原文件。');
      await _store.rememberContentHash(
        row.key,
        digest,
        fingerprint: fingerprint,
      );
    }
    runtime.retryNote = null;
    await _store.patch(row.key, status: 'creating');
    await _reloadRows();
    final target = await _store.targetFor(row.key);
    final created = await _retrying(
      row.key,
      runtime,
      'task-create',
      () => _api is ImageFindApi
          ? _api.createUpload(
              sourceId: row.sourceId,
              relativePath: row.relativePath,
              filename: row.filename,
              sizeBytes: row.sizeBytes,
              conflict: row.conflict,
              sha256: digest,
              clientTaskId: '${row.key}:$digest',
              target: target,
            )
          : _api.createUpload(
              sourceId: row.sourceId,
              relativePath: row.relativePath,
              filename: row.filename,
              sizeBytes: row.sizeBytes,
              conflict: row.conflict,
              sha256: digest,
              clientTaskId: '${row.key}:$digest',
            ),
    );
    await _rememberServer(row, created);
    if (created.handedOff) {
      await _handOff(row, created);
      return null;
    }
    return created;
  }

  /// Runs a server call with the shared retry/backoff policy.
  ///
  /// Task lookup, creation, retry and completion are as exposed to a flaky path
  /// as the chunk upload itself: on a lossy link a gateway error page used to
  /// fail a task outright instead of being retried.
  Future<void> _backoff(_Runtime runtime, Duration delay) async {
    final until = DateTime.now().add(delay);
    while (DateTime.now().isBefore(until)) {
      if (runtime.userPaused || _suspended || !_online)
        throw const UploadPaused();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<T> _retrying<T>(
    String key,
    _Runtime runtime,
    String label,
    Future<T> Function() action,
  ) async {
    var attempt = 0;
    while (true) {
      try {
        return await action();
      } on Object catch (error) {
        if (error is UploadPaused || error is UploadTaskGone) rethrow;
        if (!_online) throw const UploadPaused();
        if (error is ApiException &&
            error.statusCode == 503 &&
            error.message.contains('存储正在迁移')) {
          runtime.retryNote = '存储正在迁移，等待恢复';
          await _store.patch(key, error: runtime.retryNote);
          await _reloadRows();
          await _backoff(runtime, const Duration(seconds: 3));
          continue;
        }
        if (attempt + 1 >= uploadChunkMaxAttempts ||
            !isRetryableUploadError(error)) {
          rethrow;
        }
        final delay = uploadRetryDelay(attempt, seed: attempt);
        attempt++;
        runtime.retryNote = '第 $attempt 次重试：${_describe(error)}';
        _log(
          '$label retry $attempt in ${delay.inMilliseconds}ms: ${_describe(error)}',
        );
        await _store.patch(key, error: runtime.retryNote);
        await _reloadRows();
        await _backoff(runtime, delay);
        if (runtime.userPaused || _suspended || !_online)
          throw const UploadPaused();
      }
    }
  }

  Future<void> _linkCover(UploadEntry row, String uploadId) async {
    if (_api is ImageFindApi && _api.serverRoot != null) {
      await UploadCoverCache.link(_api.serverRoot!, uploadId, row.key);
    }
  }

  Future<void> _rememberServer(UploadEntry row, UploadTaskRecord record) async {
    await _linkCover(row, record.id);
    await _store.patch(
      row.key,
      uploadId: record.id,
      chunkSize: record.chunkSize,
      totalChunks: record.totalChunks,
      received: record.received,
      sizeBytes: record.sizeBytes > 0 ? record.sizeBytes : null,
      bytesSent: _bytesFor(record.received, record.chunkSize, row.sizeBytes),
    );
  }

  Future<void> _handOff(UploadEntry row, UploadTaskRecord record) async {
    await _linkCover(row, record.id);
    _recordBatchOutcome(row.key, 'uploaded');
    _received[row.key] = DeviceUploadTask(
      key: row.key,
      uploadId: record.id,
      filename: row.filename,
      sizeBytes: row.sizeBytes,
      bytesSent: row.sizeBytes,
      status: 'received',
      sourcePath: row.sourcePath,
      deduplicated: record.deduplicated,
      videoId: record.videoId,
    );
    await _store.release(row.key, completed: true);
    _pendingFiles.remove(row.key);
  }

  Future<void> _sendPending(
    UploadEntry row,
    UploadTaskRecord record,
    _Runtime runtime,
  ) async {
    final file = File(row.localPath);
    if (!await file.exists()) throw const ApiException(uploadReselectMessage);
    if (await file.length() != row.sizeBytes) {
      throw const ApiException('所选视频已移动或大小发生变化，请重新选择。');
    }
    final pending = pendingUploadChunks(
      sizeBytes: row.sizeBytes,
      chunkSize: record.chunkSize,
      received: record.received,
    );
    _log(
      'send ${pending.length}/${record.totalChunks} chunks '
      '(${row.sizeBytes}B, chunk=${record.chunkSize}B)',
    );
    var sent = _bytesFor(record.received, record.chunkSize, row.sizeBytes);
    runtime.sent = sent;
    final handle = await file.open();
    try {
      for (final chunk in pending) {
        if (runtime.userPaused || _suspended || !_online)
          throw const UploadPaused();
        await handle.setPosition(chunk.offset);
        final bytes = await handle.read(chunk.length);
        if (bytes.length != chunk.length) {
          throw FileSystemException(
            '读取视频分块提前结束：${bytes.length} / ${chunk.length} 字节',
            row.localPath,
          );
        }
        final digestWatch = Stopwatch()..start();
        final digest = uploadChunkDigestEnabled
            ? await chunkDigestAsync(bytes)
            : null;
        final digestMs = digestWatch.elapsedMilliseconds;
        final sendWatch = Stopwatch()..start();
        await _sendWithRetry(
          row: row,
          record: record,
          chunk: chunk,
          bytes: bytes,
          digest: digest,
          runtime: runtime,
          onProgress: (within) {
            runtime.sent = sent + within;
            _emitProgress(row.key, runtime);
          },
        );
        _log(
          'chunk ${chunk.index} ${chunk.length}B digest=${digestMs}ms '
          'send=${sendWatch.elapsedMilliseconds}ms',
        );
        sent += chunk.length;
        runtime.sent = sent;
        await _store.patch(
          row.key,
          bytesSent: sent,
          received: {...record.received, chunk.index},
        );
        record = record.copyWithReceived(chunk.index);
        _emitProgress(row.key, runtime);
      }
    } finally {
      await handle.close();
    }
  }

  Future<void> _sendWithRetry({
    required UploadEntry row,
    required UploadTaskRecord record,
    required UploadChunkSlice chunk,
    required Uint8List bytes,
    required String? digest,
    required _Runtime runtime,
    required void Function(int within) onProgress,
  }) async {
    var attempt = 0;
    while (true) {
      try {
        await _api.sendUploadChunk(
          uploadId: record.id,
          index: chunk.index,
          bytes: bytes,
          digest: digest,
          cancelled: runtime.token,
          onSendProgress: (sent, _) => onProgress(sent),
        );
        runtime.retryNote = null;
        return;
      } on Object catch (error) {
        if (error is UploadPaused || error is UploadTaskGone) rethrow;
        if (!_online) throw const UploadPaused();
        if (error is ApiException &&
            error.statusCode == 503 &&
            error.message.contains('存储正在迁移')) {
          runtime.retryNote = '存储正在迁移，等待恢复';
          await _store.patch(row.key, error: runtime.retryNote);
          await _reloadRows();
          await _backoff(runtime, const Duration(seconds: 3));
          continue;
        }
        if (attempt + 1 >= uploadChunkMaxAttempts ||
            !isRetryableUploadError(error)) {
          rethrow;
        }
        final delay = uploadRetryDelay(attempt, seed: chunk.index + attempt);
        attempt++;
        runtime.retryNote = '第 $attempt 次重试：${_describe(error)}';
        await _store.patch(row.key, error: runtime.retryNote);
        await _reloadRows();
        await _backoff(runtime, delay);
        if (runtime.userPaused || _suspended || !_online)
          throw const UploadPaused();
      }
    }
  }

  Future<StagedUpload> _adopt(UploadEntry row, _Runtime runtime) async {
    void onProgress(int copied, int copiedTotal) {
      runtime.retryNote = '正在准备文件';
      _emitProgress(row.key, runtime);
    }

    bool cancelled() => runtime.userPaused || _suspended || !_online;

    // Keep durable seekable SAF documents as original sources; providers that
    // cannot support direct resume use the native staging fallback.
    if (row.sourcePath.startsWith('content://')) {
      _log('stage document ${row.filename} from ${row.sourcePath}');
      StagedUpload staged;
      try {
        staged = await _store.adoptDocument(
          key: row.key,
          uri: row.sourcePath,
          filename: row.filename,
          onStaging: () {
            runtime.retryNote = '来源无法持续直接读取，正在创建续传副本';
            _emitProgress(row.key, runtime);
          },
        );
      } catch (_) {
        if (cancelled()) throw const UploadPaused();
        rethrow;
      }
      if (cancelled()) throw const UploadPaused();
      runtime.sent = 0;
      _emitProgress(row.key, runtime);
      return staged;
    }

    final picked = _pendingFiles[row.key];
    if (picked != null) {
      return _store.adoptFile(
        key: row.key,
        file: picked,
        onProgress: onProgress,
        isCancelled: cancelled,
      );
    }
    if (row.sourcePath.isNotEmpty && await File(row.sourcePath).exists()) {
      return _store.adoptPath(
        key: row.key,
        sourcePath: row.sourcePath,
        filename: row.filename,
        onProgress: onProgress,
        isCancelled: cancelled,
      );
    }
    throw const ApiException(uploadReselectMessage);
  }

  Future<void> _fail(String key, Object error) async {
    final stage = (await _store.row(key))?.status ?? 'preparing';
    final message =
        '${error is FileSystemException ? uploadReselectMessage : _describe(error)}\n失败阶段：$stage\n原始错误：$error';
    _recordBatchOutcome(key, 'failed');
    await _store.patch(key, status: 'failed', error: message);
    _runtime[key]?.retryNote = null;
  }

  static bool _isAuthError(Object error) =>
      error is ApiException &&
      (error.statusCode == HttpStatus.unauthorized ||
          error.statusCode == HttpStatus.forbidden);

  static String _describe(Object error) {
    if (error is ApiException) return error.message;
    if (error is UploadTaskGone) return error.message;
    if (error is FileSystemException) {
      return '本机读写失败：${error.osError?.message ?? error.message}';
    }
    return '$error';
  }

  // -------------------------------------------------------------------------
  // State
  // -------------------------------------------------------------------------

  Future<void>? _reloadPending;
  bool _reloadAgain = false;

  Future<void> _reloadRows() {
    if (_refreshDeferrals > 0) {
      _refreshDeferred = true;
      return Future.value();
    }
    if (_reloadPending != null) {
      _reloadAgain = true;
      return _reloadPending!;
    }
    return _reloadPending = _drainReloads().whenComplete(
      () => _reloadPending = null,
    );
  }

  Future<void> _drainReloads() async {
    do {
      _reloadAgain = false;
      await _readRows();
    } while (mounted && _reloadAgain);
  }

  Future<void> _readRows() async {
    if (!mounted) return;
    if (remote == null) {
      _rows = await _database.uploadQueue(
        pendingOnly: workerMode,
        lightweight: workerMode,
      );
    } else {
      final rows = <UploadEntry>[];
      var offset = 0;
      do {
        final page = await remote!.queryTasks(
          filter: pageFilter,
          offset: offset,
        );
        if (!mounted) return;
        if (!page.containsKey('items')) {
          // Compatibility with an older native host during development.
          rows.addAll(await _database.uploadQueue(lightweight: true));
          break;
        }
        rows.addAll(
          (page['items'] as List).map(
            (r) => UploadEntry.fromJson(Map<String, dynamic>.from(r as Map)),
          ),
        );
        _pageTotal = (page['total'] as num?)?.toInt() ?? rows.length;
        _historyTotal = (page['historyTotal'] as num?)?.toInt() ?? 0;
        final next = page['next'] as int?;
        if (next == null) break;
        offset = next;
      } while (rows.length < pageLimit);
      _rows = rows;
    }
    if (!mounted) return;
    _rowsByKey = {for (final row in _rows) row.key: row};
    _pruneReceived();
    _emit();
    if (remote != null) {
      _lastRemoteTasks = null;
      _remoteChanged(remote!.snapshot);
    }
  }

  /// Smooth in-chunk progress; list rebuilds are throttled to ~5 per second.
  void _emitProgress(String key, _Runtime runtime) {
    final now = DateTime.now();
    runtime.sample(now);
    if (now.difference(_lastEmit) < const Duration(milliseconds: 200)) return;
    _lastEmit = now;
    _emit();
  }

  /// Keeps only the most recent hand-off markers; the server owns the rest.
  void _pruneReceived() {
    while (_received.length > 20) {
      _received.remove(_received.keys.first);
    }
  }

  void _noteEngineError(Object error) {
    _engineError = _describe(error);
    debugPrint('[imagefind] 上传队列恢复失败：$_engineError');
  }

  /// Last fatal queue-level failure, e.g. a database error during recovery.
  String? get engineError => _engineError;
  String? _engineError;

  void _emit() {
    if (!mounted) return;
    final tasks = <DeviceUploadTask>[];
    final emitRows = workerMode
        ? _running.map((key) => _rowsByKey[key]).whereType<UploadEntry>()
        : _rows;
    for (final row in emitRows) {
      final runtime = _runtime[row.key];
      final live = runtime != null && runtime.hasProgress;
      tasks.add(
        DeviceUploadTask(
          key: row.key,
          uploadId: row.uploadId,
          filename: row.filename,
          sourcePath: row.sourcePath,
          localPath: row.localPath,
          sizeBytes: row.sizeBytes,
          bytesSent: live ? runtime.sent : row.bytesSent,
          status: row.status,
          error: runtime?.retryNote ?? row.error,
          bytesPerSecond: runtime?.bytesPerSecond ?? 0,
          canResume: const {
            'paused',
            'failed',
            'system_interrupted',
            'waiting_system',
            'schedule_failed',
            'login_required',
          }.contains(row.status),
        ),
      );
    }
    tasks.addAll(_received.values);
    state = tasks;
  }

  void _suspendRunning() {
    _suspended = true;
    // Every in-flight worker must stop: leaving one running would keep the
    // wake lock and a socket alive while the app is not visible.
    for (final runtime in _runtime.values) {
      runtime.token.cancel();
    }
  }

  void _onLifecycle(AppLifecycleState value) {
    switch (value) {
      case AppLifecycleState.resumed:
        if (_suspended) {
          _suspended = false;
          _pump();
        }
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        // iOS suspends the isolate within seconds of leaving the foreground, so
        // stop the in-flight request deliberately instead of waiting for a
        // ten-minute send timeout to make the task look stuck.
        _suspendRunning();
      case AppLifecycleState.inactive:
        // Focus loss (a dialog, the notification shade, a uiautomator overlay)
        // is not backgrounding: keep the transfer running.
        break;
    }
  }

  /// Restarts a queue that stopped without a lifecycle edge to wake it.
  ///
  /// A transfer must not depend on receiving exactly one `resumed` event: a
  /// spurious suspend, a missed event or a stalled worker would otherwise leave
  /// the row sitting at "上传中" forever with nothing driving it.  This is also
  /// where a stale suspend flag is cleared, using the binding's authoritative
  /// current state rather than a remembered edge.
  void _startHeartbeat() {
    _heartbeat ??= Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted || !_authenticated) return;
      if (_suspended) {
        if (!shouldClearSuspend(WidgetsBinding.instance.lifecycleState)) return;
        _log('heartbeat: clearing a stale suspend flag');
        _suspended = false;
      }
      if (_running.length >= _concurrency) return;
      final pending = _rows.any(
        (row) =>
            !_running.contains(row.key) &&
            row.status != 'paused' &&
            row.status != 'failed' &&
            row.status != 'received',
      );
      if (!pending) return;
      _log('heartbeat: restarting stalled queue');
      _pump();
    });
  }

  /// True when a remembered suspend flag is stale for [state].
  static bool shouldClearSuspend(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;

  Future<void> _setWakeLock(bool enabled) async {
    if (_wakeLockOn == enabled) return;
    _wakeLockOn = enabled;
    await _wakeLock(enabled);
  }

  static int _bytesFor(Set<int> received, int chunkSize, int sizeBytes) {
    if (chunkSize <= 0) return 0;
    return received.fold<int>(0, (sum, index) {
      final start = index * chunkSize;
      return sum + (sizeBytes - start).clamp(0, chunkSize);
    });
  }

  static List<int> _intList(dynamic value) => value is List
      ? value.map((item) => int.tryParse('$item')).whereType<int>().toList()
      : const [];
}

/// In-memory transfer progress for the running task.
class _Runtime {
  _Runtime({required this.token});

  UploadCancellationToken token;
  bool userPaused = false;
  bool networkInterrupted = false;
  int sent = 0;
  String? retryNote;

  /// Completes once the worker has stopped touching this task's payload.
  final Completer<void> finished = Completer<void>();

  void markFinished() {
    if (!finished.isCompleted) finished.complete();
  }

  final TransferRate _rate = TransferRate();
  bool get hasProgress => sent > 0;
  double get bytesPerSecond => _rate.bytesPerSecond ?? 0;
  void sample(DateTime now) => _rate.sample(sent);
}

final deviceUploadProvider =
    StateNotifierProvider<DeviceUploadController, List<DeviceUploadTask>>((
      ref,
    ) {
      final controller = DeviceUploadController(
        ref.watch(apiProvider),
        ref.watch(offlineDatabaseProvider),
        remote: AndroidTransferHost.supported
            ? AndroidTransferHost.instance
            : null,
      );
      ref.listen<SessionState>(sessionProvider, (_, next) {
        if (next.stage == SessionStage.authenticated) {
          controller.onAuthenticated();
        } else {
          controller.onSessionLost();
        }
      }, fireImmediately: true);
      return controller;
    });

/// Batch aggregate for the transfer centre.
///
/// Derived from the engine's state so it recomputes on every progress emit,
/// while the batch bookkeeping itself stays inside the controller.
final deviceUploadBatchProvider = Provider<UploadBatch?>((ref) {
  ref.watch(deviceUploadProvider);
  return ref.read(deviceUploadProvider.notifier).batch;
});

/// Whether this platform can import a whole folder.
final folderUploadSupportedProvider = FutureProvider<bool>(
  (ref) => ref.watch(deviceUploadProvider.notifier).documentsSupported(),
);
