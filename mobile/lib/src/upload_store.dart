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
import 'native_upload_hash.dart';

/// Shown when the staged payload is gone and the video must be picked again.
const String uploadReselectMessage = '原文件不可读取或暂存文件已丢失，请重新选择文件。';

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

void _hashFileIsolate((String, int?, SendPort) request) async {
  final (path, expectedSize, port) = request;
  try {
    final file = await File(path).open();
    final output = _DigestSink();
    final input = sha256.startChunkedConversion(output);
    var read = 0;
    var lastReported = 0;
    try {
      final total = await file.length();
      if (expectedSize != null && total != expectedSize) {
        throw FileSystemException(
          '文件长度不一致：预期 $expectedSize 字节，实际 $total 字节',
          path,
        );
      }
      await file.setPosition(0);
      port.send({'ready': true});
      while (read < total) {
        final block = await file.read(min(256 * 1024, total - read));
        if (block.isEmpty) {
          throw FileSystemException('文件读取提前结束：已读取 $read / $total 字节', path);
        }
        input.add(block);
        read += block.length;
        if (read - lastReported >= 4 * 1024 * 1024 || read == total) {
          port.send(read / total);
          lastReported = read;
        }
      }
    } finally {
      await file.close();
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
class _HashSession {
  final port = ReceivePort();
  final result = Completer<String>();
  final ready = Completer<void>();
  late final Future<Isolate> isolate;
  late final StreamSubscription<dynamic> subscription;
  Capability? pauseToken;
  double progress = 0;
  _HashSession(String path, int? expectedSize) {
    isolate = Isolate.spawn(_hashFileIsolate, (
      path,
      expectedSize,
      port.sendPort,
    ));
    subscription = port.listen((message) {
      if (message is double) {
        progress = message;
      } else if (message is String && !result.isCompleted) {
        result.complete(message);
      } else if (message is Map && message['ready'] == true) {
        if (!ready.isCompleted) ready.complete();
      } else if (message is Map && !result.isCompleted) {
        result.completeError(
          FileSystemException('无法读取文件：${message['error']}', path),
        );
      }
    });
    result.future.ignore();
  }
  Future<void> dispose() async {
    (await isolate).kill(priority: Isolate.immediate);
    await subscription.cancel();
    port.close();
  }
}

final _hashSessions = <String, _HashSession>{};

void forgetHashSessions(String key) {
  if (Platform.isAndroid) unawaited(const NativeUploadHasher().forget(key));
  for (final name
      in _hashSessions.keys
          .where((name) => name.startsWith('$key:'))
          .toList()) {
    unawaited(_hashSessions.remove(name)!.dispose());
  }
}

Future<String> hashUploadFile(
  String path, {
  int? expectedSize,
  void Function(double)? onProgress,
  bool Function()? isCancelled,
  String? cacheKey,
}) async {
  if (isCancelled?.call() == true) throw const UploadPaused();
  if (Platform.isAndroid) {
    return const NativeUploadHasher().hash(
      path,
      size: expectedSize ?? await File(path).length(),
      cacheKey: cacheKey,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }
  if (cacheKey != null && !_hashSessions.containsKey(cacheKey)) {
    final prefix = '${cacheKey.split(':').first}:';
    for (final name in _hashSessions.keys.toList()) {
      final previous = _hashSessions[name]!;
      if (previous.pauseToken != null &&
          (name.startsWith(prefix) || _hashSessions.length >= 8)) {
        _hashSessions.remove(name);
        await previous.dispose();
      }
    }
  }
  final session = cacheKey == null
      ? _HashSession(path, expectedSize)
      : _hashSessions.putIfAbsent(
          cacheKey,
          () => _HashSession(path, expectedSize),
        );
  final isolate = await session.isolate;
  if (session.pauseToken != null) {
    isolate.resume(session.pauseToken!);
    session.pauseToken = null;
  }
  final paused = Completer<String>();
  final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
    onProgress?.call(session.progress);
    if (isCancelled?.call() == true && !paused.isCompleted) {
      // Wait until the isolate owns its own file handle before its caller closes SAF.
      if (session.ready.isCompleted && !session.result.isCompleted) {
        if (cacheKey != null) session.pauseToken = isolate.pause();
        paused.completeError(const UploadPaused());
      }
    }
  });
  var keep = false;
  try {
    final digest = await Future.any([session.result.future, paused.future]);
    onProgress?.call(1);
    return digest;
  } on UploadPaused {
    keep = cacheKey != null;
    rethrow;
  } finally {
    timer.cancel();
    if (!keep) {
      if (cacheKey != null) _hashSessions.remove(cacheKey);
      await session.dispose();
    }
  }
}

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

  Future<String> payloadFingerprint(String path) async {
    final source = await openReadable(path);
    try {
      final stat = await File(source.path).stat();
      return jsonEncode([
        path,
        source.identity,
        stat.size,
        stat.modified.microsecondsSinceEpoch,
        stat.changed.microsecondsSinceEpoch,
      ]);
    } finally {
      await source.close();
    }
  }

  Future<String?> reusableContentHash(String key, String path) async {
    final file = await _hashRecord(key);
    if (!await file.exists()) return null;
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    return value['fingerprint'] == await payloadFingerprint(path)
        ? value['sha256'] as String?
        : null;
  }

  Future<void> rememberContentHash(
    String key,
    String digest, {
    String? fingerprint,
  }) async {
    final file = await _hashRecord(key);
    await file.parent.create(recursive: true);
    final part = File('${file.path}.part');
    await part.writeAsString(
      jsonEncode({'sha256': digest, 'fingerprint': fingerprint}),
      flush: true,
    );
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
  Future<List<FolderVideo>> listFolderVideos(
    String treeUri, {
    void Function(int)? onProgress,
    bool Function()? isCancelled,
  }) => _documents is PlatformDocumentStager
      ? _documents.listVideos(
          treeUri,
          onProgress: onProgress,
          isCancelled: isCancelled,
        )
      : _documents.listVideos(treeUri);

  /// Copies a picked document into staging via the platform bridge.
  ///
  /// The native side writes straight into `upload_queue/<key>/<name>`, so the
  /// payload lands exactly where a picker file would after adoption.
  Future<StagedUpload> adoptDocument({
    required String key,
    required String uri,
    required String filename,
    void Function()? onStaging,
    bool allowDirect = true,
    int? expectedSize,
  }) async {
    final documents = _documents;
    if (allowDirect && documents is PlatformDocumentStager) {
      final source = await documents.openDocument(uri);
      if (source != null) {
        try {
          return StagedUpload(key: key, path: uri, sizeBytes: source.sizeBytes);
        } finally {
          await source.close();
        }
      }
    }
    onStaging?.call();
    final path = await _documents.stage(key: key, uri: uri, filename: filename);
    final target = File(path);
    if (!await target.exists()) {
      throw const ApiException('本机暂存副本未生成，请重新选择文件。');
    }
    final actual = await target.length();
    if (actual <= 0) {
      throw const ApiException('所选视频为空或无法读取，请重新选择。');
    }
    return _finishAdoption(key, target, expectedSize ?? actual);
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

  Future<File> _contextFile(String key) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(key))
      throw ArgumentError('Invalid task key');
    final directory = Directory('${(await root()).path}/targets');
    await directory.create(recursive: true);
    return File('${directory.path}/$key.json');
  }

  Future<void> saveTarget(String key, Map<String, dynamic> target) =>
      _database.saveUploadTarget(key, target);

  Future<Map<String, dynamic>> targetFor(String key) async {
    final saved = await _database.uploadTarget(key);
    if (saved != null) return saved;
    final file = await _contextFile(key);
    if (!await file.exists()) return {};
    return Map<String, dynamic>.from(
      jsonDecode(await file.readAsString()) as Map,
    );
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
  Future<void> release(String key, {bool completed = false}) async {
    forgetHashSessions(key);
    final row = await _database.uploadFor(key);
    if (completed && row?.uploadId != null) {
      await _database.linkUploadHistory(row!.uploadId!, key);
      final context = await _database.transferContext('upload', key);
      final server = context?['server'];
      if (server is String)
        await _database.cacheClientUpload(server, {
          'id': row.uploadId,
          'filename': row.filename,
          'status': 'transferring',
          'size_bytes': row.sizeBytes,
          'bytes_received': row.sizeBytes,
          'progress': 1,
          'stage_label': '已上传到 NAS，等待服务器处理',
        });
    }
    await _database.finishUploadProgress(
      key,
      row?.sizeBytes ?? 0,
      completed: completed,
    );
    await _database.removeUpload(key);
    await discardPayload(key);
    final target = await _contextFile(key);
    if (await target.exists()) await target.delete();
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
    final directory = await root();
    if (!await directory.exists()) return 0;
    await for (final entity in directory.list()) {
      if (entity is! Directory) continue;
      final key = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final row = await _database.uploadFor(key);
      if (row == null) continue;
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
      if (row.localPath.isEmpty ||
          !row.localPath.startsWith(
            '${(await root()).path}${Platform.pathSeparator}',
          ))
        continue;
      // Never expire the only resumable copy of a paused or failed task.
      if (row.status != 'cancelled') continue;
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
      final source = File(path);
      final declared = await source.length();
      final target = await _targetFile(key, file.name);
      await _copyFile(
        source,
        target,
        total: declared,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      return _finishAdoption(key, target, declared);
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
    // Borrow the original. Cleanup only owns upload_queue/<key>, never this path.
    return StagedUpload(key: key, path: source.path, sizeBytes: declared);
  }

  Future<ReadableDocument> openReadable(String path) async {
    if (path.trim().isEmpty || path.startsWith('/proc/self/fd/')) {
      throw FileSystemException('上传来源句柄已失效，需要重新打开原文件', path);
    }
    if (!path.startsWith('content://')) {
      return ReadableDocument(path, await File(path).length(), () async {});
    }
    final documents = _documents;
    final source = documents is PlatformDocumentStager
        ? await documents.openDocument(path)
        : null;
    if (source == null) throw const ApiException(uploadReselectMessage);
    return source;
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
    try {
      final source = await openReadable(row.localPath);
      try {
        return source.sizeBytes == row.sizeBytes;
      } finally {
        await source.close();
      }
    } on Object {
      return false;
    }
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
      if (await payloadIntact(row)) continue;
      await patch(
        row.key,
        localPath: '',
        status: 'failed',
        error: uploadReselectMessage,
      );
    }
    return removed;
  }
}
