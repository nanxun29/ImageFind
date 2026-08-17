import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'models.dart';
import 'offline_database.dart';
import 'state.dart';

class DeviceUploadTask {
  const DeviceUploadTask({
    required this.key,
    required this.filename,
    this.progress = 0,
    this.status = 'queued',
    this.uploadId,
    this.error,
    this.canRetry = false,
  });

  final String key;
  final String filename;
  final double progress;
  final String status;
  final String? uploadId;
  final String? error;
  final bool canRetry;

  DeviceUploadTask copyWith({
    double? progress,
    String? status,
    String? uploadId,
    String? error,
    bool? canRetry,
  }) => DeviceUploadTask(
    key: key,
    filename: filename,
    progress: progress ?? this.progress,
    status: status ?? this.status,
    uploadId: uploadId ?? this.uploadId,
    error: error,
    canRetry: canRetry ?? this.canRetry,
  );

  Map<String, dynamic> toJson() => {
    'id': uploadId ?? key,
    'type': 'device_upload',
    'filename': filename,
    'progress': progress,
    'status': status,
    'error': error,
    'can_retry': canRetry,
    'local_key': key,
  };
}

class DeviceUploadController extends StateNotifier<List<DeviceUploadTask>> {
  DeviceUploadController(this._api) : super(const []);
  final ImageFindApi _api;
  final Map<String, ({String path, int size, File? temporary})> _payloads = {};

  Future<void> start(PlatformFile file, String sourceId) async {
    var path = file.path;
    final size = await file.length();
    File? temporary;
    if (size <= 0) {
      throw const ApiException('无法读取所选视频，请重新选择。');
    }
    if (path == null || path.isEmpty) {
      final cache = await getTemporaryDirectory();
      temporary = File(
        '${cache.path}${Platform.pathSeparator}upload-${DateTime.now().microsecondsSinceEpoch}-${_safeFileName(file.name)}',
      );
      final sink = temporary.openWrite();
      try {
        await for (final chunk in file.readAsByteStream()) {
          sink.add(chunk);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      path = temporary.path;
    }
    final key = '${DateTime.now().microsecondsSinceEpoch}-${file.name}';
    _payloads[key] = (path: path, size: size, temporary: temporary);
    state = [
      DeviceUploadTask(key: key, filename: file.name),
      ...state.where((item) => item.status != 'completed').take(9),
    ];
    try {
      _replace(key, (task) => task.copyWith(status: 'receiving'));
      final id = await _api.uploadVideoFile(
        path: path,
        filename: file.name,
        sizeBytes: size,
        sourceId: sourceId,
        onCreated: (id) => _replace(
          key,
          (task) => task.copyWith(uploadId: id, canRetry: true),
        ),
        onProgress: (sent, total) => _replace(
          key,
          (task) => task.copyWith(
            status: 'receiving',
            progress: total <= 0 ? 0 : sent / total,
          ),
        ),
      );
      _replace(
        key,
        (task) => task.copyWith(
          status: 'completed',
          progress: 1,
          uploadId: id,
          canRetry: false,
        ),
      );
    } on ApiException catch (error) {
      _replace(
        key,
        (task) => task.copyWith(
          status: 'failed',
          error: error.message,
          canRetry: task.uploadId != null,
        ),
      );
      rethrow;
    } catch (error) {
      _replace(
        key,
        (task) => task.copyWith(
          status: 'failed',
          error: '$error',
          canRetry: task.uploadId != null,
        ),
      );
      rethrow;
    } finally {
      final current = state.where((task) => task.key == key).firstOrNull;
      final completed = state
          .where((task) => task.key == key)
          .any((task) => task.status == 'completed');
      if (completed || current?.canRetry != true) {
        if (temporary != null && await temporary.exists()) {
          await temporary.delete();
        }
        _payloads.remove(key);
      }
    }
  }

  Future<void> retry(String key) async {
    final task = state.where((item) => item.key == key).firstOrNull;
    final payload = _payloads[key];
    if (task?.uploadId == null || payload == null) {
      throw const ApiException('原视频已不可用，请重新选择文件。');
    }
    _replace(
      key,
      (item) =>
          item.copyWith(status: 'receiving', error: null, canRetry: false),
    );
    try {
      await _api.resumeVideoUpload(
        uploadId: task!.uploadId!,
        path: payload.path,
        sizeBytes: payload.size,
        onProgress: (sent, total) => _replace(
          key,
          (item) => item.copyWith(
            progress: total <= 0 ? 0 : sent / total,
            status: 'receiving',
          ),
        ),
      );
      _replace(
        key,
        (item) =>
            item.copyWith(status: 'completed', progress: 1, canRetry: false),
      );
      if (payload.temporary case final temporary?) {
        if (await temporary.exists()) await temporary.delete();
      }
      _payloads.remove(key);
    } on ApiException catch (error) {
      _replace(
        key,
        (item) => item.copyWith(
          status: 'failed',
          error: error.message,
          canRetry: true,
        ),
      );
      rethrow;
    }
  }

  static String _safeFileName(String input) =>
      input.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  void _replace(
    String key,
    DeviceUploadTask Function(DeviceUploadTask task) update,
  ) {
    state = [for (final task in state) task.key == key ? update(task) : task];
  }
}

final deviceUploadProvider =
    StateNotifierProvider<DeviceUploadController, List<DeviceUploadTask>>(
      (ref) => DeviceUploadController(ref.watch(apiProvider)),
    );

class OfflineDownloadController extends StateNotifier<Set<String>> {
  OfflineDownloadController(this._api, this._database) : super(const {});
  final ImageFindApi _api;
  final OfflineDatabase _database;

  Future<void> download(VideoRecord video) async {
    if (state.contains(video.id)) return;
    state = {...state, video.id};
    var progressWrite = Future<void>.value();
    try {
      final root = await getApplicationDocumentsDirectory();
      final directory = Directory(
        '${root.path}${Platform.pathSeparator}offline',
      );
      await directory.create(recursive: true);
      final extension = _extension(video.downloadUrl ?? video.playbackUrl);
      final base = _safeName(video.title).isEmpty
          ? video.id
          : _safeName(video.title);
      final suffix = video.id.length <= 8 ? video.id : video.id.substring(0, 8);
      final localPath =
          '${directory.path}${Platform.pathSeparator}$base-$suffix$extension';
      final partialPath = '$localPath.part';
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
          onProgress: onProgress,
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
          onProgress: onProgress,
        );
      }
      await progressWrite;
      final target = File(localPath);
      if (await target.exists()) await target.delete();
      await partial.rename(localPath);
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
          status: const Value('failed'),
          error: Value(error is ApiException ? error.message : '$error'),
          updatedAt: Value(DateTime.now()),
        ),
      );
      rethrow;
    } finally {
      state = {...state}..remove(video.id);
    }
  }

  static String _safeName(String input) {
    final safe = input
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .trim()
        .replaceAll(RegExp(r'[. ]+$'), '');
    return safe.length <= 72 ? safe : safe.substring(0, 72);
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
      ),
    );

final offlineDownloadsProvider = StreamProvider<List<OfflineEntry>>(
  (ref) => ref.watch(offlineDatabaseProvider).watchDownloads(),
);
