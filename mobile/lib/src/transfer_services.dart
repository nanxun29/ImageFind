import 'package:crypto/crypto.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'direct_media.dart';
import 'models.dart';
import 'offline_database.dart';
import 'state.dart';
import 'upload_api.dart';
import 'transfer_host.dart';
import 'transfer_progress.dart';
import 'update_coalescing.dart';

/// Downloads a library video into the app's offline cache with Range resume.
///
/// Device uploads live in `upload_engine.dart`.
class OfflineDownloadController extends StateNotifier<Set<String>> {
  OfflineDownloadController(
    this._api,
    this._database, {
    this.remote,
    this.acquirePermit,
  }) : super(const {}) {
    if (remote != null) {
      _remoteSubscription = remote!.changes.stream.listen((snapshot) {
        final next = Set<String>.from(snapshot['downloads'] as List? ?? []);
        if (mounted && !setEquals(state, next)) state = next;
      });
    }
  }
  Set<String> get activeTasks => state;
  final Map<String, Map<String, dynamic>> _liveProgress = {};
  final Map<String, TransferRate> _rates = {};
  Map<String, Map<String, dynamic>> get liveProgress => {
    for (final entry in _liveProgress.entries)
      entry.key: {
        ...entry.value,
        'bytesPerSecond': _rates[entry.key]?.bytesPerSecond,
      },
  };
  final AndroidTransferHost? remote;
  final Future<void Function()> Function(UploadCancellationToken)?
  acquirePermit;
  StreamSubscription<Map<String, dynamic>>? _remoteSubscription;
  final ImageFindApi _api;
  final OfflineDatabase _database;
  final Map<String, UploadCancellationToken> _tokens = {};
  final Map<String, Completer<void>> _finished = {};
  final Map<String, String> _stops = {};

  Future<void> pause(String videoId) => remote != null
      ? remote!.command('pause', kind: 'download', key: videoId)
      : _stop(videoId, 'paused');
  Future<void> cancel(String videoId) async {
    if (remote != null) {
      await remote!.command('cancel', kind: 'download', key: videoId);
      return;
    }
    await _stop(videoId, 'cancelled');
    final row = await _database.downloadFor(videoId);
    if (row?.partialPath != null) {
      final root = await _offlineDirectory();
      if (_isInside(root.path, row!.partialPath!)) {
        final file = File(row.partialPath!);
        if (await file.exists()) await file.delete();
        for (final suffix in ['.source.json', '.source.json.tmp']) {
          final checkpoint = File('${file.path}$suffix');
          if (await checkpoint.exists()) await checkpoint.delete();
        }
      }
    }
  }

  Future<void> _stop(String videoId, String status) async {
    _stops[videoId] = status;
    final pending = _finished[videoId];
    _tokens[videoId]?.cancel();
    if (pending != null) await pending.future;
    final row = await _database.downloadFor(videoId);
    if (row != null && row.status != 'completed') {
      await _database.setDownloadStatus(videoId, status);
    }
  }

  @override
  void dispose() {
    unawaited(_remoteSubscription?.cancel());
    for (final token in _tokens.values) {
      token.cancel();
    }
    super.dispose();
  }

  Future<void> clearHistory(String videoId) async {
    if (remote != null) {
      await remote!.command('clearHistory', kind: 'download', key: videoId);
      return;
    }
    await _database.hideDownloadHistory(videoId);
  }

  Future<void> remove(String videoId) async {
    if (remote != null) {
      await remote!.command('delete', kind: 'download', key: videoId);
      return;
    }
    await _stop(videoId, 'cancelled');
    final entry = await _database.downloadFor(videoId);
    if (entry == null) return;
    final directory = await _offlineDirectory();
    for (final path in <String?>[
      entry.localPath,
      entry.partialPath,
      if (entry.partialPath != null) '${entry.partialPath}.source.json',
      if (entry.partialPath != null) '${entry.partialPath}.source.json.tmp',
    ]) {
      if (path == null || path.isEmpty) continue;
      if (!_isInside(directory.path, path)) {
        throw const ApiException('拒绝删除离线目录之外的文件。');
      }
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    await _database.removeDownload(videoId);
    await _database.removeTransfer('download', videoId);
  }

  Future<void> reconcileMissingFiles() async {
    if (remote != null) return;
    final entries = await _database.watchDownloads().first;
    for (final entry in entries) {
      if (entry.status == 'downloading' && !state.contains(entry.videoId)) {
        await _database.setDownloadStatus(
          entry.videoId,
          'paused',
          error: '上次下载已中断，可继续',
        );
      }
      if (entry.status != 'completed' || entry.localPath.isEmpty) continue;
      if (await File(entry.localPath).exists()) continue;
      await _database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: entry.videoId,
          title: entry.title,
          localPath: entry.localPath,
          partialPath: Value(entry.partialPath),
          bytesDownloaded: Value(entry.bytesDownloaded),
          totalBytes: Value(entry.totalBytes),
          status: const Value('missing'),
          error: const Value('本机文件已丢失'),
          updatedAt: Value(DateTime.now()),
        ),
      );
    }
  }

  Future<void> download(
    VideoRecord video, {
    bool proxy = false,
    DirectAccessManifest? directAccess,
  }) async {
    if (remote != null) {
      final owner = await _database.transferContext('download', video.id);
      if (owner != null && owner['server'] != _api.serverRoot) {
        throw const ApiException('请连接任务所属服务器后继续。');
      }
      final previous = await _database.downloadFor(video.id);
      if (previous?.status == 'completed') return;
      await _database.bindTransfer(
        'download',
        video.id,
        _api.serverRoot!,
        cellular: remote!.defaultCellular,
        payload: jsonEncode({
          'video': video.toJson(),
          'proxy': proxy,
          'requested_transport': proxy ? 'proxy' : 'auto',
        }),
      );
      await _database.updateTransfer(
        'download',
        video.id,
        payload: jsonEncode({
          'video': video.toJson(),
          'proxy': proxy,
          'requested_transport': proxy ? 'proxy' : 'auto',
        }),
      );
      await _database.syncProgressBatch(_api.serverRoot!, 'download', [
        {
          'task_key': video.id,
          'size': previous?.totalBytes ?? 0,
          'done': previous?.bytesDownloaded ?? 0,
          'status': 'queued',
        },
      ]);
      await _database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: previous?.localPath ?? '',
          partialPath: Value(previous?.partialPath),
          bytesDownloaded: Value(previous?.bytesDownloaded ?? 0),
          totalBytes: Value(previous?.totalBytes),
          status: const Value('queued'),
        ),
      );
      await _database.hideDownloadHistory(video.id, hidden: false);
      await remote!.bind(_api);
      await remote!.command('resume', kind: 'download', key: video.id);
      await remote!.schedule();
      return;
    }
    if (state.contains(video.id)) return;
    state = {...state, video.id};
    _stops.remove(video.id);
    final token = UploadCancellationToken();
    _tokens[video.id] = token;
    final finished = Completer<void>();
    _finished[video.id] = finished;
    var lastProgressWrite = DateTime.fromMillisecondsSinceEpoch(0);
    int? lastProgressReceived, lastProgressTotal;
    var progressWrite = Future<void>.value();
    void Function()? releasePermit;
    try {
      releasePermit = await acquirePermit?.call(token);
      final directory = await _offlineDirectory();
      await directory.create(recursive: true);
      final imageExtension = video.imageFormat.toLowerCase().replaceAll(
        RegExp(r'[^a-z0-9]'),
        '',
      );
      final extension = video.isImage
          ? '.${imageExtension.isNotEmpty
                ? imageExtension
                : video.mimeType.split('/').last == 'jpeg'
                ? 'jpg'
                : video.mimeType.startsWith('image/')
                ? video.mimeType.split('/').last
                : 'img'}'
          : _extension(video.downloadUrl ?? video.playbackUrl);
      final base = _safeName(video.title).isEmpty
          ? video.id
          : _safeName(video.title);
      final suffix = video.id.length <= 8 ? video.id : video.id.substring(0, 8);
      final existing = await _database.downloadFor(video.id);
      final localPath =
          existing != null &&
              existing.localPath.isNotEmpty &&
              _isInside(directory.path, existing.localPath)
          ? existing.localPath
          : '${directory.path}${Platform.pathSeparator}${sha256.convert(utf8.encode(_api.downloadScopeKey)).toString().substring(0, 12)}-$base-$suffix$extension';
      final partialPath =
          existing?.partialPath != null &&
              _isInside(directory.path, existing!.partialPath!)
          ? existing.partialPath!
          : '$localPath.part';
      final partial = File(partialPath);
      final offset = await partial.exists() ? await partial.length() : 0;
      await _database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: localPath,
          partialPath: Value(partialPath),
          bytesDownloaded: Value(offset),
          status: const Value('downloading'),
          error: const Value(null),
          updatedAt: Value(DateTime.now()),
        ),
      );
      await _database.hideDownloadHistory(video.id, hidden: false);
      final owner = await _database.transferContext('download', video.id);
      final transport = Map<String, dynamic>.from(
        jsonDecode('${owner?['payload'] ?? '{}'}') as Map,
      );
      transport['requested_transport'] = proxy ? 'proxy' : 'auto';
      transport['proxy'] = proxy;
      await _database.bindTransfer(
        'download',
        video.id,
        _api.serverRoot ?? '',
        payload: jsonEncode(transport),
      );
      bool usingProxy = proxy || video.isImage;
      void recordTransport(String actual, {String? reason}) {
        transport['actual_transport'] = actual;
        if (reason != null)
          transport['fallback_reason'] = reason.replaceAll(
            RegExp(r'https?://\S+'),
            '[链接]',
          );
        transport['transport_updated_at'] = DateTime.now().toIso8601String();
        final payload = jsonEncode(transport);
        progressWrite = progressWrite.then(
          (_) =>
              _database.updateTransfer('download', video.id, payload: payload),
        );
      }

      final rate = _rates[video.id] = TransferRate();
      rate.sample(offset);
      void onProgress(int received, int? total) {
        if (received == lastProgressReceived && total == lastProgressTotal)
          return;
        lastProgressReceived = received;
        lastProgressTotal = total;
        final actual = usingProxy ? 'proxy' : 'direct';
        if (transport['actual_transport'] != actual) recordTransport(actual);
        rate.sample(received);
        _liveProgress[video.id] = {
          'actual_transport': transport['actual_transport'],
          'fallback_reason': transport['fallback_reason'],
          'done': received,
          'size': total ?? 0,
          'bytesPerSecond': rate.bytesPerSecond,
        };
        final now = DateTime.now();
        if (now.difference(lastProgressWrite) < const Duration(seconds: 1) &&
            received != total)
          return;
        lastProgressWrite = now;
        progressWrite = progressWrite.then(
          (_) => _database.saveDownload(
            OfflineEntriesCompanion.insert(
              videoId: video.id,
              title: video.title,
              localPath: localPath,
              partialPath: Value(partialPath),
              bytesDownloaded: Value(received),
              totalBytes: Value(total),
              status: const Value('downloading'),
              error: const Value(null),
              updatedAt: Value(DateTime.now()),
            ),
          ),
        );
      }

      Future<void> attempt(int start) => _api.downloadVideoToFile(
        video: video,
        partialPath: partialPath,
        offset: start,
        proxy: usingProxy,
        directAccess: usingProxy ? null : directAccess,
        onProgress: onProgress,
        cancelled: token,
      );
      try {
        try {
          await attempt(offset);
        } on ApiException catch (error) {
          if (offset <= 0 ||
              error.statusCode != HttpStatus.requestedRangeNotSatisfiable)
            rethrow;
          await partial.writeAsBytes(const []);
          await attempt(0);
        }
      } catch (error) {
        if (token.isCancelled ||
            error is UploadPaused ||
            error is FileSystemException ||
            !(error is ApiException ||
                error is DirectMediaException ||
                error is SocketException ||
                error is TimeoutException ||
                error is FormatException) ||
            usingProxy ||
            error is DirectDownloadException && !error.fallbackAllowed ||
            error is ApiException &&
                error is! DirectDownloadException &&
                {401, 403}.contains(error.statusCode))
          rethrow;
        await progressWrite;
        usingProxy = true;
        recordTransport(
          'unknown',
          reason: error is ApiException ? error.message : '直连不可用，自动切换服务器中转',
        );
        await progressWrite;
        await partial.writeAsBytes(const [], flush: true);
        for (final suffix in ['.source.json', '.source.json.tmp']) {
          final checkpoint = File('$partialPath$suffix');
          if (await checkpoint.exists()) await checkpoint.delete();
        }
        lastProgressReceived = null;
        lastProgressTotal = null;
        _liveProgress[video.id] = {
          'done': 0,
          'size': video.sizeBytes,
          'actual_transport': 'unknown',
        };
        await attempt(0);
      }
      await progressWrite;
      if (token.isCancelled) throw const UploadPaused();
      final validation = File('$partialPath.source.json');
      if (await validation.exists()) {
        await _database.updateTransfer(
          'download',
          video.id,
          validator: await validation.readAsString(),
        );
      }
      final target = File(localPath);
      if (await target.exists()) await target.delete();
      await partial.rename(localPath);
      if (await validation.exists()) await validation.delete();
      final total = await target.length();
      await _database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: localPath,
          partialPath: const Value(null),
          bytesDownloaded: Value(total),
          totalBytes: Value(total),
          status: const Value('completed'),
          error: const Value(null),
          updatedAt: Value(DateTime.now()),
        ),
      );
    } catch (error) {
      await progressWrite.catchError((_) {});
      final existing = await _database.downloadFor(video.id);
      await _database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: existing?.localPath ?? '',
          partialPath: Value(existing?.partialPath),
          bytesDownloaded: Value(existing?.bytesDownloaded ?? 0),
          totalBytes: Value(existing?.totalBytes),
          status: Value(
            token.isCancelled ? (_stops[video.id] ?? 'paused') : 'failed',
          ),
          error: Value(
            token.isCancelled
                ? null
                : (error is ApiException ? error.message : '$error'),
          ),
          updatedAt: Value(DateTime.now()),
        ),
      );
      if (token.isCancelled) throw const UploadPaused();
      rethrow;
    } finally {
      _liveProgress.remove(video.id);
      _rates.remove(video.id);
      releasePermit?.call();
      _tokens.remove(video.id);
      _finished.remove(video.id);
      if (mounted) state = {...state}..remove(video.id);
      finished.complete();
    }
  }

  static String _safeName(String input) {
    final safe = input
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim()
        .replaceAll(RegExp(r'[. ]+$'), '');
    return safe.length <= 72 ? safe : safe.substring(0, 72);
  }

  static Future<Directory> _offlineDirectory() async {
    final root = await getApplicationDocumentsDirectory();
    return Directory('${root.path}${Platform.pathSeparator}offline');
  }

  static bool _isInside(String root, String target) {
    String normalize(String path) {
      final parts = File(path).absolute.path.replaceAll('\\', '/').split('/');
      final resolved = <String>[];
      for (final part in parts) {
        if (part.isEmpty || part == '.') continue;
        if (part == '..') {
          if (resolved.length > 1) resolved.removeLast();
        } else {
          resolved.add(part);
        }
      }
      return resolved.join('/').toLowerCase();
    }

    final normalizedRoot = normalize(root);
    final normalizedTarget = normalize(target);
    return normalizedTarget == normalizedRoot ||
        normalizedTarget.startsWith('$normalizedRoot/');
  }

  static String _extension(String? url) {
    final path = Uri.tryParse(url ?? '')?.path ?? '';
    final dot = path.lastIndexOf('.');
    if (dot < 0 || path.length - dot > 7) return '.mp4';
    return path.substring(dot).toLowerCase();
  }
}

final offlineDownloadControllerProvider =
    StateNotifierProvider<OfflineDownloadController, Set<String>>(
      (ref) => OfflineDownloadController(
        ref.watch(apiProvider),
        ref.watch(offlineDatabaseProvider),
        remote: AndroidTransferHost.supported
            ? AndroidTransferHost.instance
            : null,
      ),
    );

final offlineDownloadsProvider = StreamProvider<List<OfflineEntry>>((ref) {
  final database = ref.watch(offlineDatabaseProvider);
  final server = ref.watch(apiProvider).serverRoot;
  Future<List<OfflineEntry>> owned(List<OfflineEntry> _) =>
      database.ownedDownloads(server);
  if (!AndroidTransferHost.supported)
    return database.watchDownloads().asyncMap(owned);
  // Drift watchers are isolate-local; the headless engine owns all writes.
  Stream<List<OfflineEntry>> pollLocalDownloads() async* {
    final host = AndroidTransferHost.instance;
    await host.initialize();
    yield await database.ownedDownloads(server);
    Object? version = [host.snapshot['epoch'], host.snapshot['taskRevision']];
    await for (final snapshot in host.changes.stream) {
      final next = [snapshot['epoch'], snapshot['taskRevision']];
      if (sameSnapshot(version, next)) continue;
      version = next;
      yield await database.ownedDownloads(server);
    }
  }

  return pollLocalDownloads();
});

class TransferDownloadPage {
  const TransferDownloadPage(this.items, this.total);
  final List<OfflineEntry> items;
  final int total;
  bool get hasMore => total > items.length;
}

final transferDownloadLimitProvider = StateProvider<int>((_) => 100);
final transferDownloadFilterProvider = StateProvider<String>((_) => 'all');
final transferDownloadPageProvider = StreamProvider<TransferDownloadPage>((
  ref,
) {
  final limit = ref.watch(transferDownloadLimitProvider);
  final filter = ref.watch(transferDownloadFilterProvider);
  ref.watch(apiProvider.select((api) => api.serverRoot));
  if (!AndroidTransferHost.supported) {
    final value = ref.watch(offlineDownloadsProvider);
    return Stream.value(
      TransferDownloadPage(
        value.valueOrNull ?? const [],
        value.valueOrNull?.length ?? 0,
      ),
    );
  }
  Stream<TransferDownloadPage> pages() async* {
    final host = AndroidTransferHost.instance;
    await host.initialize();
    Future<TransferDownloadPage> load() async {
      final items = <OfflineEntry>[];
      int offset = 0, total = 0;
      do {
        final page = await host.queryTasks(
          kind: 'download',
          filter: filter,
          offset: offset,
        );
        if (!page.containsKey('items'))
          return const TransferDownloadPage([], 0);
        items.addAll(
          (page['items'] as List).map(
            (r) => OfflineEntry.fromJson(Map<String, dynamic>.from(r as Map)),
          ),
        );
        total = (page['total'] as num?)?.toInt() ?? items.length;
        final next = page['next'] as int?;
        if (next == null) break;
        offset = next;
      } while (items.length < limit);
      return TransferDownloadPage(items, total);
    }

    var version = [host.snapshot['epoch'], host.snapshot['taskRevision']];
    yield await load();
    await for (final snapshot in host.changes.stream) {
      final next = [snapshot['epoch'], snapshot['taskRevision']];
      if (sameSnapshot(version, next)) continue;
      version = next;
      yield await load();
    }
  }

  return pages();
});

final hiddenDownloadHistoryProvider = StreamProvider<Set<String>>(
  (ref) => ref.watch(offlineDatabaseProvider).watchHiddenDownloadHistory(),
);
