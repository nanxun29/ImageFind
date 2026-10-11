import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'offline_database.dart';
import 'saf_documents.dart';
import 'upload_api.dart';

/// Shown when the staged payload is gone and the video must be picked again.
const String uploadReselectMessage = '本地暂存文件已丢失，请重新选择文件。';

/// Chunk send attempts before a task is reported as failed.
const int uploadChunkMaxAttempts = 4;

/// Backoff per attempt index, in seconds.  A short jitter keeps several tasks
/// from retrying in lockstep after the same NAS hiccup.
const List<int> uploadChunkBackoffSeconds = [1, 3, 7];

/// Verifying every chunk costs one SHA-256 pass over the payload.  Kept behind a
/// constant so throughput can be measured and the check switched off without
/// touching the transport.
const bool uploadChunkDigestEnabled = true;

/// A payload that has been adopted into the app's own staging directory.
class StagedUpload {
  const StagedUpload({
    required this.key,
    required this.path,
    required this.sizeBytes,
  });

  final String key;
  final String path;
  final int sizeBytes;
}

/// True when retrying the very same request could plausibly succeed.
///
/// Deliberate pauses, expired server tasks and validation failures (chunk size,
/// quota, read-only source) must never be retried: they would either spin or
/// hide a real error behind a timeout.
bool isRetryableUploadError(Object error) {
  if (error is UploadPaused || error is UploadTaskGone) return false;
  // A gateway/proxy error page is transient by nature.
  if (error is ApiResponseFormatException) return true;
  if (error is ApiException) {
    final status = error.statusCode;
    if (status == null) return true;
    return const {408, 425, 429, 500, 502, 503, 504}.contains(status);
  }
  return error is SocketException ||
      error is TimeoutException ||
      error is HttpException;
}

/// Deterministic backoff so it can be unit tested; [seed] only adds jitter.
Duration uploadRetryDelay(int attempt, {int seed = 0}) {
  final index = attempt.clamp(0, uploadChunkBackoffSeconds.length - 1);
  final seconds = uploadChunkBackoffSeconds[index];
  final jitter = seconds * 0.3 * ((seed.abs() % 100) / 100);
  return Duration(milliseconds: ((seconds + jitter) * 1000).round());
}

/// Hex SHA-256 of one chunk, matching the server's `X-Chunk-SHA256` check.
String chunkDigest(Uint8List bytes) => sha256.convert(bytes).toString();

/// Same digest off the UI isolate; a 16 MiB hash otherwise janks the list.
Future<String> chunkDigestAsync(Uint8List bytes) =>
    Isolate.run(() => sha256.convert(bytes).toString());

void _hashFileIsolate((String, SendPort) request) async {
  final (path, port) = request;
  try {
    final file = File(path);
    final total = await file.length();
    final output = _DigestSink();
    final input = sha256.startChunkedConversion(output);
    var read = 0;
    var lastReported = 0;
    await for (final block in file.openRead()) {
      input.add(block);
      read += block.length;
      if (read - lastReported >= 4 * 1024 * 1024 || read == total) {
        port.send(read / total);
        lastReported = read;
      }
    }
    input.close();
    port.send(output.value.toString());
  } on Object catch (error) {
    port.send({'error': error.toString()});
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Stream the file on a separate isolate. Killing the isolate makes pause and
/// cancellation responsive even during a large local hash pass.
Future<String> hashUploadFile(
  String path, {
  void Function(double)? onProgress,
  bool Function()? isCancelled,
}) async {
  if (isCancelled?.call() == true) throw const UploadPaused();
  final port = ReceivePort();
  final completion = Completer<String>();
  final isolate = await Isolate.spawn(_hashFileIsolate, (path, port.sendPort));
  final subscription = port.listen((message) {
    if (completion.isCompleted) return;
    if (isCancelled?.call() == true) {
      completion.completeError(const UploadPaused());
      return;
    }
    if (message is double) {
      onProgress?.call(message);
    } else if (message is String) {
      completion.complete(message);
    } else if (message is Map) {
      completion.completeError(
        FileSystemException('无法读取文件：${message['error']}', path),
      );
    }
  });
  final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
    if (isCancelled?.call() == true && !completion.isCompleted)
      completion.completeError(const UploadPaused());
  });
  try {
    return await completion.future;
  } finally {
    timer.cancel();
    isolate.kill(priority: Isolate.immediate);
    await subscription.cancel();
    port.close();
  }
}

/// Owns the durable half of the upload queue: the Drift rows and the staged
/// payload files in the app support directory.
class UploadStore {
  UploadStore(this._database, {DocumentStager? documents})
    : _documents = documents ?? PlatformDocumentStager();

  final OfflineDatabase _database;
  final DocumentStager _documents;

  Future<void> cancelStage(String key) async {
    final documents = _documents;
    if (documents is PlatformDocumentStager) await documents.cancel(key);
  }

  Future<File> _hashRecord(String key) async => File(
    '${(await root()).path}${Platform.pathSeparator}.hashes${Platform.pathSeparator}$key.json',
  );

  Future<String?> contentHash(String key) async {
    final file = await _hashRecord(key);
    if (!await file.exists()) return null;
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return value['sha256'] as String?;
  }

  Future<void> rememberContentHash(String key, String digest) async {
    final file = await _hashRecord(key);
    await file.parent.create(recursive: true);
    final part = File('${file.path}.part');
    await part.writeAsString(jsonEncode({'sha256': digest}), flush: true);
    if (await file.exists()) await file.delete();
    await part.rename(file.path);
  }

  /// Whether this platform can upload a whole folder.
  Future<bool> documentsSupported() async {
    final documents = _documents;
    return documents is PlatformDocumentStager
        ? documents.resolveSupport()
        : documents.isSupported;
  }

  /// Opens the system folder picker; `null` when the user cancelled.
  Future<String?> pickDirectory() => _documents.pickDirectory();

  /// Every video under the picked tree, recursively.
  Future<List<FolderVideo>> listFolderVideos(String treeUri) =>
      _documents.listVideos(treeUri);

  /// Copies a picked document into staging via the platform bridge.
  ///
  /// The native side writes straight into `upload_queue/<key>/<name>`, so the
  /// payload lands exactly where a picker file would after adoption.
  Future<StagedUpload> adoptDocument({
    required String key,
    required String uri,
    required String filename,
  }) async {
    final path = await _documents.stage(key: key, uri: uri, filename: filename);
    final target = File(path);
    if (!await target.exists()) {
      throw const ApiException('本机暂存副本未生成，请重新选择文件。');
    }
    final actual = await target.length();
    if (actual <= 0) {
      throw const ApiException('所选视频为空或无法读取，请重新选择。');
    }
    return StagedUpload(key: key, path: target.path, sizeBytes: actual);
  }

  static final Random _random = Random.secure();

  /// Stable local key; survives restarts and precedes the server upload id.
  static String newKey() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final suffix = _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$stamp-$suffix';
  }

  /// Basename safe for the staging directory, keeping the extension.
  static String safeFileName(String input) {
    final base = input.split(RegExp(r'[/\\]')).last.trim();
    final cleaned = base.replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_');
    final trimmed = cleaned.replaceAll(RegExp(r'[. ]+$'), '');
    final name = trimmed.isEmpty || trimmed == '.' || trimmed == '..'
        ? 'upload.bin'
        : trimmed;
    return name.length <= 120 ? name : name.substring(name.length - 120);
  }

  Future<Directory> root() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}${Platform.pathSeparator}upload_queue');
  }

  Future<List<UploadEntry>> queue() => _database.uploadQueue();

  Future<List<UploadEntry>> resumable() => _database.resumableUploads();

  Future<UploadEntry?> row(String key) => _database.uploadFor(key);

  Stream<List<UploadEntry>> watch() => _database.watchUploads();

  Future<void> save(UploadEntriesCompanion value) =>
      _database.saveUpload(value);

  /// Row-level update.  `null` means "leave unchanged"; pass the explicit clear
  /// flags for nullable columns.
  Future<void> patch(
    String key, {
    String? uploadId,
    bool clearUploadId = false,
    String? localPath,
    String? sourcePath,
    int? chunkSize,
    int? totalChunks,
    Set<int>? received,
    int? bytesSent,
    int? sizeBytes,
    String? status,
    String? error,
    bool clearError = false,
  }) {
    final values = UploadEntriesCompanion(
      uploadId: clearUploadId
          ? const Value(null)
          : uploadId == null
          ? const Value.absent()
          : Value(uploadId),
      localPath: localPath == null ? const Value.absent() : Value(localPath),
      sourcePath: sourcePath == null ? const Value.absent() : Value(sourcePath),
      chunkSize: chunkSize == null ? const Value.absent() : Value(chunkSize),
      totalChunks: totalChunks == null
          ? const Value.absent()
          : Value(totalChunks),
      receivedJson: received == null
          ? const Value.absent()
          : Value(jsonEncode(received.toList()..sort())),
      bytesSent: bytesSent == null ? const Value.absent() : Value(bytesSent),
      sizeBytes: sizeBytes == null ? const Value.absent() : Value(sizeBytes),
      status: status == null ? const Value.absent() : Value(status),
      error: clearError
          ? const Value(null)
          : error == null
          ? const Value.absent()
          : Value(error),
      updatedAt: Value(DateTime.now()),
    );
    return (_database.update(
      _database.uploadEntries,
    )..where((row) => row.key.equals(key))).write(values);
  }

  /// Removes the row and its staged payload.
  Future<void> release(String key) async {
    await _database.removeUpload(key);
    await discardPayload(key);
    final hash = await _hashRecord(key);
    if (await hash.exists()) await hash.delete();
  }

  /// Deletes one staged payload directory while keeping its row.
  ///
  /// The delete is retried because a payload can still be held open by an
  /// in-flight read on platforms that refuse to unlink open files.
  Future<void> discardPayload(String key) async {
    final directory = Directory(
      '${(await root()).path}${Platform.pathSeparator}$key',
    );
    for (var attempt = 0; attempt < 4; attempt++) {
      if (!await directory.exists()) return;
      try {
        await directory.delete(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    }
  }

  /// The single file staged for [key], when the directory holds exactly one.
  Future<File?> stagedFile(String key) async {
    final directory = Directory(
      '${(await root()).path}${Platform.pathSeparator}$key',
    );
    if (!await directory.exists()) return null;
    final files = <File>[];
    await for (final entity in directory.list()) {
      if (entity is File && !entity.path.endsWith('.part')) files.add(entity);
    }
    return files.length == 1 ? files.first : null;
  }

  /// Re-adopts payloads that were staged but never recorded, which happens when
  /// the process dies between the rename and the row update.
  Future<int> recoverStaged() async {
    var recovered = 0;
    for (final row in await _database.uploadQueue()) {
      if (row.localPath.isNotEmpty) continue;
      final file = await stagedFile(row.key);
      if (file == null) continue;
      if (await file.length() != row.sizeBytes) continue;
      await patch(row.key, localPath: file.path);
      recovered++;
    }
    return recovered;
  }

  /// Bounds the staging footprint of abandoned tasks.
  ///
  /// A payload kept for a long-abandoned retry costs as much device storage as
  /// the video itself, so it is dropped once the task has been idle for
  /// [maxAge].  The row survives and asks for a re-selection.
  Future<int> pruneStalePayloads({
    Duration maxAge = const Duration(days: 7),
  }) async {
    final cutoff = DateTime.now().subtract(maxAge);
    var pruned = 0;
    for (final row in await _database.uploadQueue()) {
      if (row.localPath.isEmpty) continue;
      if (!const {'failed', 'paused'}.contains(row.status)) continue;
      if (row.updatedAt.isAfter(cutoff)) continue;
      await discardPayload(row.key);
      await patch(
        row.key,
        localPath: '',
        status: 'failed',
        error: uploadReselectMessage,
      );
      pruned++;
    }
    return pruned;
  }

  /// Adopts a picked file into the staging directory.
  ///
  /// Android and iOS already hand back a full copy inside the app sandbox, so
  /// this is normally a cheap rename on the same volume instead of a second
  /// full-size copy.
  Future<StagedUpload> adoptFile({
    required String key,
    required PlatformFile file,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final path = file.path;
    if (path != null && path.isNotEmpty) {
      return adoptPath(
        key: key,
        sourcePath: path,
        filename: file.name,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    final declared = await file.length();
    if (declared <= 0) {
      throw const ApiException('无法读取所选视频，请重新选择。');
    }
    final target = await _targetFile(key, file.name);
    await _streamToFile(
      file.readAsByteStream(),
      target,
      total: declared,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    return _finishAdoption(key, target, declared);
  }

  /// Adopts a payload that already exists on disk (the picker's own sandbox
  /// copy, or a file left behind by an interrupted enqueue).
  Future<StagedUpload> adoptPath({
    required String key,
    required String sourcePath,
    required String filename,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw const ApiException('所选视频已移动或大小发生变化，请重新选择。');
    }
    final declared = await source.length();
    if (declared <= 0) {
      throw const ApiException('无法读取所选视频，请重新选择。');
    }
    final target = await _targetFile(key, filename);
    if (target.path != source.path) {
      final stopwatch = Stopwatch()..start();
      var moved = false;
      try {
        await source.rename(target.path);
        moved = true;
      } on FileSystemException {
        moved = false;
      }
      if (!moved) {
        await _copyFile(
          source,
          target,
          total: declared,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        try {
          await source.delete();
        } on FileSystemException {
          // The picker's own cache copy is disposable; the OS reclaims it.
        }
      }
      debugPrint(
        '[if-upload] adopt $key ${moved ? 'rename' : 'copy'} '
        '${declared}B in ${stopwatch.elapsedMilliseconds}ms',
      );
    }
    return _finishAdoption(key, target, declared);
  }

  Future<void> _streamToFile(
    Stream<List<int>> bytes,
    File target, {
    required int total,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final sink = target.openWrite();
    var copied = 0;
    try {
      await for (final chunk in bytes) {
        if (isCancelled?.call() ?? false) throw const UploadPaused();
        sink.add(chunk);
        copied += chunk.length;
        onProgress?.call(copied, total);
      }
      await sink.flush();
      await sink.close();
    } on Object {
      await sink.close().catchError((_) {});
      try {
        if (await target.exists()) await target.delete();
      } on FileSystemException {
        // Best effort cleanup of a partial staging copy.
      }
      rethrow;
    }
  }

  Future<void> _copyFile(
    File source,
    File target, {
    required int total,
    void Function(int copied, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final input = await source.open();
    final output = await target.open(mode: FileMode.write);
    const bufferSize = 1024 * 1024;
    var copied = 0;
    try {
      while (copied < total) {
        if (isCancelled?.call() ?? false) throw const UploadPaused();
        final remaining = total - copied;
        final bytes = await input.read(
          remaining < bufferSize ? remaining : bufferSize,
        );
        if (bytes.isEmpty) break;
        await output.writeFrom(bytes);
        copied += bytes.length;
        onProgress?.call(copied, total);
      }
      await output.flush();
    } on Object {
      try {
        if (await target.exists()) await target.delete();
      } on FileSystemException {
        // Best effort cleanup of a partial staging copy.
      }
      rethrow;
    } finally {
      await output.close();
      await input.close();
    }
  }

  Future<File> _targetFile(String key, String filename) async {
    final directory = Directory(
      '${(await root()).path}${Platform.pathSeparator}$key',
    );
    await directory.create(recursive: true);
    return File(
      '${directory.path}${Platform.pathSeparator}${safeFileName(filename)}',
    );
  }

  Future<StagedUpload> _finishAdoption(
    String key,
    File target,
    int declared,
  ) async {
    final actual = await target.length();
    if (actual != declared) {
      try {
        await target.delete();
      } on FileSystemException {
        // Reported through the exception below.
      }
      throw const ApiException('所选视频已移动或大小发生变化，请重新选择。');
    }
    return StagedUpload(key: key, path: target.path, sizeBytes: actual);
  }

  /// True when the staged payload still matches the recorded size.
  Future<bool> payloadIntact(UploadEntry row) async {
    if (row.localPath.isEmpty) return false;
    final file = File(row.localPath);
    if (!await file.exists()) return false;
    return await file.length() == row.sizeBytes;
  }

  /// Drops staging directories the queue no longer knows about and marks rows
  /// whose payload vanished so the UI can ask for a re-selection.
  Future<int> sweepOrphans() async {
    final rows = await _database.uploadQueue();
    final known = {for (final row in rows) row.key};
    var removed = 0;
    final directory = await root();
    if (await directory.exists()) {
      await for (final entity in directory.list()) {
        if (entity is! Directory) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        if (name == '.hashes' || known.contains(name)) continue;
        try {
          await entity.delete(recursive: true);
          removed++;
        } on FileSystemException {
          // Retried on the next launch.
        }
      }
    }
    for (final row in rows) {
      if (row.localPath.isEmpty) continue;
      if (await File(row.localPath).exists()) continue;
      await patch(
        row.key,
        localPath: '',
        status: 'failed',
        error: '本地暂存文件已丢失，请重新选择文件。',
      );
    }
    return removed;
  }
}
