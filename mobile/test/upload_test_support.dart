import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/saf_documents.dart';
import 'package:imagefind_mobile/src/upload_api.dart';

/// Points `path_provider` at [directory] so staging lands in the test sandbox.
void useSupportDirectory(Directory directory) {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async => directory.path);
}

/// Polls until [predicate] holds, so tests never depend on fixed delays.
Future<void> waitFor(
  bool Function() predicate, {
  String description = 'condition',
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// A picked file whose payload lives at [path] on disk, or in [bytes] when the
/// platform handed back a `content://` uri with no path.
base class FakePlatformFile extends PlatformFile {
  FakePlatformFile(this.path, {required this.name, Uint8List? bytes})
    : _bytes = bytes;

  @override
  final String? path;

  @override
  final String name;

  final Uint8List? _bytes;

  @override
  Uri get uri =>
      path == null ? Uri.parse('content://fake/$name') : Uri.file(path!);

  @override
  XFile get xFile => XFile(path ?? '', name: name);

  @override
  Future<int> length() async =>
      _bytes?.length ?? (path == null ? 0 : File(path!).length());

  @override
  Future<Uint8List> readAsBytes() async => _bytes ?? File(path!).readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() => _bytes != null
      ? Stream.value(_bytes)
      : File(path!).openRead().map(Uint8List.fromList);
}

/// In-memory stand-in for the server's upload endpoints.
class FakeUploadApi implements UploadApi {
  FakeUploadApi({this.chunkSize = 4});

  final int chunkSize;

  /// Server-side task rows keyed by upload id.
  final Map<String, Map<String, dynamic>> tasks = {};

  /// `"<uploadId>:<index>"` in the order chunks were accepted.
  final List<String> chunkLog = [];

  /// Digest sent with each chunk, aligned with [chunkLog].
  final List<String?> digestLog = [];

  /// Ids for which [uploadTask] reports the task has expired.
  final Set<String> goneIds = {};

  final List<String?> createdHashes = [];
  final List<String?> createdClientIds = [];
  bool instantDuplicate = false;
  int createCount = 0;
  int cancelCount = 0;
  int discardCount = 0;
  int retryCount = 0;
  int completeCount = 0;

  /// When true every request is rejected as an expired session.
  bool authFailure = false;

  /// Consumed one at a time: the next N chunk sends fail.
  int chunkFailuresRemaining = 0;
  int chunkFailureStatus = 503;

  /// Chunks reported missing by the first N `complete` calls.
  int missingOnFirstComplete = 0;

  /// Consumed one at a time: the next N task lookups answer with HTML instead of
  /// JSON, as a router or gateway error page does on a flaky path.
  int nonJsonLookupsRemaining = 0;

  /// Consumed one at a time: the next N task lookups hang until the request
  /// ceiling turns them into a timeout.
  int hungLookupsRemaining = 0;

  /// When set, cancelling on the server fails with this error.
  Object? cancelError;

  /// When set, `sendUploadChunk` waits for this before succeeding.
  Completer<void>? blockChunks;

  /// Sizes passed to [createUpload], in order.
  final List<int> createdSizes = [];

  UploadTaskRecord record(String id) =>
      UploadTaskRecord.fromJson(Map<String, dynamic>.from(tasks[id]!));

  void _guardAuth() {
    if (authFailure) {
      throw const ApiException('登录已失效，请重新登录。', statusCode: 401);
    }
  }

  List<int> _missing(String id) {
    final task = tasks[id]!;
    final total = task['total_chunks'] as int;
    final received = (task['received_chunks'] as List).cast<int>().toSet();
    return [
      for (var index = 0; index < total; index++)
        if (!received.contains(index)) index,
    ];
  }

  @override
  Future<UploadTaskRecord> createUpload({
    required String sourceId,
    required String relativePath,
    required String filename,
    required int sizeBytes,
    required String conflict,
    String? sha256,
    String? clientTaskId,
  }) async {
    _guardAuth();
    createCount++;
    createdSizes.add(sizeBytes);
    createdHashes.add(sha256);
    createdClientIds.add(clientTaskId);
    final id = 'upload-$createCount';
    tasks[id] = {
      'id': id,
      'status': instantDuplicate ? 'completed' : 'receiving',
      'deduplicated': instantDuplicate,
      if (instantDuplicate) 'video_id': 'existing-video',
      'stage': 'receiving',
      'stage_label': '正在接收浏览器上传',
      'chunk_size': chunkSize,
      'total_chunks': (sizeBytes / chunkSize).ceil(),
      'size_bytes': sizeBytes,
      'received_chunks': <int>[],
      'bytes_received': 0,
      'progress': 0.0,
      'filename': filename,
      'source_id': sourceId,
      'can_cancel': true,
    };
    return record(id);
  }

  @override
  Future<UploadTaskRecord> uploadTask(String uploadId) async {
    _guardAuth();
    if (hungLookupsRemaining > 0) {
      hungLookupsRemaining--;
      // What a request stalled in the TCP retransmit queue looks like once the
      // client's request ceiling fires.
      throw TimeoutException('服务器响应超时，请检查网络路径后重试。');
    }
    if (nonJsonLookupsRemaining > 0) {
      nonJsonLookupsRemaining--;
      throw const ApiResponseFormatException(
        '服务器返回了非 JSON 响应（/uploads）：<!doctype html>。可能是网关或代理错误页，请检查网络路径。',
      );
    }
    if (goneIds.contains(uploadId) || !tasks.containsKey(uploadId)) {
      throw const UploadTaskGone('服务器上的上传任务已过期。');
    }
    return record(uploadId);
  }

  @override
  Future<UploadPage> uploadPage({int page = 1, int pageSize = 20}) async {
    final records = [for (final id in tasks.keys) record(id)];
    return UploadPage(
      items: records,
      statusItems: [
        for (final item in records)
          if (item.active || item.status == 'failed') item,
      ],
      activeCount: records.where((item) => item.active).length,
      failedCount: records.where((item) => item.status == 'failed').length,
      total: records.length,
    );
  }

  @override
  Future<void> sendUploadChunk({
    required String uploadId,
    required int index,
    required Uint8List bytes,
    required UploadCancellationToken cancelled,
    String? digest,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    final gate = blockChunks;
    if (gate != null && !gate.isCompleted) {
      await Future.any([gate.future, cancelled.whenCancelled]);
      if (cancelled.isCancelled) throw const UploadPaused();
    }
    if (cancelled.isCancelled) throw const UploadPaused();
    if (chunkFailuresRemaining > 0) {
      chunkFailuresRemaining--;
      onSendProgress?.call(bytes.length ~/ 2, bytes.length);
      throw ApiException('上游暂时不可用', statusCode: chunkFailureStatus);
    }
    final task = tasks[uploadId]!;
    (task['received_chunks'] as List).add(index);
    task['bytes_received'] = (task['bytes_received'] as int) + bytes.length;
    task['progress'] =
        (task['bytes_received'] as int) / (task['size_bytes'] as int);
    chunkLog.add('$uploadId:$index');
    digestLog.add(digest);
    onSendProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<Map<String, dynamic>> completeUpload(String uploadId) async {
    completeCount++;
    if (missingOnFirstComplete > 0) {
      missingOnFirstComplete--;
      // Genuinely drop an acknowledged chunk, so the follow-up pass has real
      // work to do and reports it back as missing.
      final received = (tasks[uploadId]!['received_chunks'] as List);
      final dropped = received.isNotEmpty ? received.removeAt(0) as int : 0;
      return {
        'completed': false,
        'missing_chunks': [dropped],
      };
    }
    final missing = _missing(uploadId);
    if (missing.isEmpty) {
      tasks[uploadId]!['status'] = 'queued';
      tasks[uploadId]!['stage'] = 'queued';
      tasks[uploadId]!['stage_label'] = '等待上传通道';
      return {'completed': true, 'job_id': 'job-$uploadId'};
    }
    return {'completed': false, 'missing_chunks': missing};
  }

  @override
  Future<void> cancelUpload(String uploadId) async {
    final failure = cancelError;
    if (failure != null) throw failure;
    cancelCount++;
    tasks.remove(uploadId);
  }

  @override
  Future<void> discardUploadRecovery(String uploadId) async {
    discardCount++;
    tasks.remove(uploadId);
  }

  @override
  Future<void> retryUpload(String uploadId) async {
    retryCount++;
    tasks[uploadId]?['status'] = 'queued';
    tasks[uploadId]?['stage'] = 'queued';
  }
}

/// In-memory stand-in for the Android SAF folder bridge.
class FakeDocumentStager implements DocumentStager {
  FakeDocumentStager({
    required this.sandbox,
    this.supported = true,
    this.tree = 'content://tree/root',
    List<FolderVideo>? videos,
  }) : videos = videos ?? const [];

  final Directory sandbox;
  final bool supported;
  final String tree;
  final List<FolderVideo> videos;

  /// `"<key>|<uri>"` for every staged document, in order.
  final List<String> staged = [];

  int pickCount = 0;

  @override
  bool get isSupported => supported;

  @override
  Future<String?> pickDirectory() async {
    pickCount++;
    return supported ? tree : null;
  }

  @override
  Future<List<FolderVideo>> listVideos(String treeUri) async => videos;

  @override
  Future<String> stage({
    required String key,
    required String uri,
    required String filename,
  }) async {
    final video = videos.firstWhere(
      (item) => item.uri == uri,
      orElse: () =>
          FolderVideo(uri: uri, name: filename, sizeBytes: 8, relativePath: ''),
    );
    final directory = Directory(
      '${sandbox.path}${Platform.pathSeparator}upload_queue'
      '${Platform.pathSeparator}$key',
    );
    await directory.create(recursive: true);
    final target = File('${directory.path}${Platform.pathSeparator}$filename');
    await target.writeAsBytes(
      Uint8List.fromList(
        List<int>.generate(video.sizeBytes.clamp(1, 1 << 20), (i) => i % 251),
      ),
    );
    staged.add('$key|$uri');
    return target.path;
  }
}

/// Writes [bytes] to a fresh file under [directory].
Future<File> writePayload(
  Directory directory,
  String name,
  int bytes, {
  int seed = 1,
}) async {
  final file = File('${directory.path}${Platform.pathSeparator}$name');
  final random = Random(seed);
  await file.writeAsBytes(
    Uint8List.fromList([
      for (var index = 0; index < bytes; index++) random.nextInt(256),
    ]),
  );
  return file;
}
