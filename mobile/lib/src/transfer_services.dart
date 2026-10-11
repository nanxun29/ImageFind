import 'dart:async';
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
        if (mounted)
          state = Set<String>.from(snapshot['downloads'] as List? ?? []);
      });
    }
  }
  Set<String> get activeTasks => state;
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
        payload: jsonEncode({'video': video.toJson(), 'proxy': proxy}),
      );
      await _database.updateTransfer(
        'download',
        video.id,
        payload: jsonEncode({'video': video.toJson(), 'proxy': proxy}),
      );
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
    var progressWrite = Future<void>.value();
    void Function()? releasePermit;
    try {
      releasePermit = await acquirePermit?.call(token);
      final directory = await _offlineDirectory();
      await directory.create(recursive: true);
      final extension = _extension(video.downloadUrl ?? video.playbackUrl);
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
          : '${directory.path}${Platform.pathSeparator}$base-$suffix$extension';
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
      void onProgress(int received, int? total) {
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

      try {
        await _api.downloadVideoToFile(
          video: video,
          partialPath: partialPath,
          offset: offset,
          proxy: proxy,
          directAccess: directAccess,
          onProgress: onProgress,
          cancelled: token,
        );
      } on ApiException catch (error) {
        if (offset <= 0 ||
            error.statusCode != HttpStatus.requestedRangeNotSatisfiable) {
          rethrow;
        }
        await partial.writeAsBytes(const []);
        await _api.downloadVideoToFile(
          video: video,
          partialPath: partialPath,
          offset: 0,
          proxy: proxy,
          directAccess: null,
          onProgress: onProgress,
          cancelled: token,
        );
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
  if (!AndroidTransferHost.supported) return database.watchDownloads();
  // Drift watchers are isolate-local; the headless engine owns all writes.
  return Stream.periodic(
    const Duration(seconds: 1),
  ).asyncMap((_) => database.watchDownloads().first);
});
