import 'dart:async';
import 'dart:typed_data';

/// Cooperative cancellation shared by the upload engine and the transport.
///
/// The engine owns one token per task.  Pausing a task cancels the token, which
/// aborts the in-flight chunk request without turning a deliberate pause into a
/// user-visible failure.  Deliberately independent of `dio` so tests can drive
/// the engine with a fake transport.
class UploadCancellationToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }

  /// Runs [listener] immediately when already cancelled, otherwise on cancel.
  void onCancel(void Function() listener) {
    if (isCancelled) {
      listener();
      return;
    }
    unawaited(whenCancelled.then((_) => listener()));
  }
}

/// Raised when the server no longer knows the task we are appending chunks to.
///
/// The engine reacts by creating a fresh task instead of failing the upload.
class UploadTaskGone implements Exception {
  const UploadTaskGone(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised when the user paused (or the app backgrounded) the running task.
class UploadPaused implements Exception {
  const UploadPaused();

  @override
  String toString() => '已暂停';
}

/// One upload task exactly as the server reports it.
class UploadTaskRecord {
  const UploadTaskRecord({
    required this.id,
    required this.status,
    required this.stage,
    required this.stageLabel,
    required this.chunkSize,
    required this.totalChunks,
    required this.sizeBytes,
    required this.received,
    required this.bytesReceived,
    required this.progress,
    required this.filename,
    required this.sourceId,
    required this.title,
    required this.error,
    required this.message,
    required this.failureStage,
    required this.recoveryState,
    required this.recoveryMode,
    required this.canRetry,
    required this.canCancel,
    required this.requiresReupload,
    required this.deduplicated,
    required this.stages,
    required this.receivedAt,
    this.videoId,
    this.thumbnailUrl,
    this.transferDoneBytes,
    this.transferTotalBytes,
    this.transferSpeed,
    this.transferPhase,
  });

  factory UploadTaskRecord.fromJson(Map<String, dynamic> json) {
    return UploadTaskRecord(
      id: '${json['id'] ?? ''}',
      status: '${json['status'] ?? ''}',
      stage: '${json['stage'] ?? json['status'] ?? ''}',
      stageLabel: '${json['stage_label'] ?? ''}',
      chunkSize: _asPositiveInt(json['chunk_size'], 4 * 1024 * 1024),
      totalChunks: _asInt(json['total_chunks']),
      sizeBytes: _asInt(json['size_bytes']),
      received: _intSet(json['received_chunks']),
      bytesReceived: _asInt(json['bytes_received']),
      transferDoneBytes: (json['transfer_done_bytes'] as num?)?.toInt(),
      transferTotalBytes: (json['transfer_total_bytes'] as num?)?.toInt(),
      transferSpeed: (json['transfer_speed'] as num?)?.toDouble(),
      transferPhase: json['transfer_phase']?.toString(),
      progress: _asDouble(json['progress'] ?? json['receive_progress']),
      filename: '${json['filename'] ?? ''}',
      sourceId: '${json['source_id'] ?? ''}',
      title: '${json['title'] ?? ''}',
      error: '${json['error'] ?? ''}',
      message: '${json['message'] ?? ''}',
      failureStage: '${json['failure_stage'] ?? ''}',
      recoveryState: '${json['recovery_state'] ?? ''}',
      recoveryMode: '${json['recovery_mode'] ?? ''}',
      canRetry: json['can_retry'] == true,
      canCancel: json['can_cancel'] == true,
      requiresReupload: json['requires_reupload'] == true,
      deduplicated: json['deduplicated'] == true,
      stages: [
        for (final step
            in (json['stages'] is List ? json['stages'] as List : const []))
          if (step is Map) Map<String, dynamic>.from(step),
      ],
      videoId: json['video_id']?.toString(),
      thumbnailUrl: json['thumbnail_url']?.toString(),
      receivedAt: DateTime.now(),
    );
  }

  final String id;
  final String status;
  final String stage;
  final String stageLabel;
  final int chunkSize;
  final int totalChunks;
  final int sizeBytes;
  final Set<int> received;
  final int bytesReceived;
  final int? transferDoneBytes, transferTotalBytes;
  final double? transferSpeed;
  final String? transferPhase;
  final double progress;
  final String filename;
  final String sourceId;
  final String title;
  final String error;
  final String message;
  final String failureStage;
  final String recoveryState;
  final String recoveryMode;
  final bool canRetry;
  final bool canCancel;
  final bool requiresReupload;
  final bool deduplicated;
  final List<Map<String, dynamic>> stages;
  final DateTime receivedAt;
  final String? videoId, thumbnailUrl;

  /// The server is still accepting chunks for this task.
  bool get receiving => status == 'receiving';

  /// Every chunk arrived and the server owns the rest of the pipeline.
  bool get handedOff => const {
    'queued',
    'transferring',
    'indexing',
    'completed',
  }.contains(status);

  bool get active => const {
    'receiving',
    'queued',
    'transferring',
    'indexing',
  }.contains(status);

  String get displayName => title.isNotEmpty ? title : filename;

  /// A failed task whose recovery copy still exists can be retried server-side.
  bool get retryableOnServer =>
      status == 'failed' &&
      const {'available', 'catalog'}.contains(recoveryState);

  /// The same record with one more chunk acknowledged locally.
  UploadTaskRecord copyWithReceived(int index) => UploadTaskRecord(
    id: id,
    status: status,
    stage: stage,
    stageLabel: stageLabel,
    chunkSize: chunkSize,
    totalChunks: totalChunks,
    sizeBytes: sizeBytes,
    received: {...received, index},
    bytesReceived: bytesReceived,
    progress: progress,
    filename: filename,
    sourceId: sourceId,
    title: title,
    error: error,
    message: message,
    failureStage: failureStage,
    recoveryState: recoveryState,
    recoveryMode: recoveryMode,
    canRetry: canRetry,
    canCancel: canCancel,
    requiresReupload: requiresReupload,
    deduplicated: deduplicated,
    stages: stages,
    receivedAt: receivedAt,
    videoId: videoId,
    thumbnailUrl: thumbnailUrl,
  );

  static int _asInt(dynamic value) {
    if (value is int) return value;
    return int.tryParse('$value') ?? 0;
  }

  static double _asDouble(dynamic value) {
    if (value is num) return value.toDouble().clamp(0.0, 1.0);
    return double.tryParse('$value')?.clamp(0.0, 1.0) ?? 0;
  }

  static int _asPositiveInt(dynamic value, int fallback) {
    final parsed = _asInt(value);
    return parsed > 0 ? parsed : fallback;
  }

  static Set<int> _intSet(dynamic value) =>
      value is List ? value.map((item) => _asInt(item)).toSet() : <int>{};
}

/// One page of the task history plus the small live-state set.
class UploadPage {
  const UploadPage({
    required this.items,
    required this.statusItems,
    required this.activeCount,
    required this.failedCount,
    required this.total,
  });

  factory UploadPage.fromJson(Map<String, dynamic> json) => UploadPage(
    items: _records(json['items']),
    statusItems: _records(json['status_items']),
    activeCount: UploadTaskRecord._asInt(json['active_count']),
    failedCount: UploadTaskRecord._asInt(json['failed_count']),
    total: UploadTaskRecord._asInt(json['total']),
  );

  static const empty = UploadPage(
    items: [],
    statusItems: [],
    activeCount: 0,
    failedCount: 0,
    total: 0,
  );

  final List<UploadTaskRecord> items;
  final List<UploadTaskRecord> statusItems;
  final int activeCount;
  final int failedCount;
  final int total;

  /// Live/failed tasks followed by the current history page, de-duplicated.
  List<UploadTaskRecord> get all {
    final seen = <String>{};
    return [
      for (final record in [...statusItems, ...items])
        if (record.id.isNotEmpty && seen.add(record.id)) record,
    ];
  }

  static List<UploadTaskRecord> _records(dynamic value) => value is List
      ? [
          for (final item in value)
            if (item is Map)
              UploadTaskRecord.fromJson(Map<String, dynamic>.from(item)),
        ]
      : const [];
}

/// The subset of the server API the upload engine depends on.
abstract interface class UploadApi {
  Future<UploadTaskRecord> createUpload({
    required String sourceId,
    required String relativePath,
    required String filename,
    required int sizeBytes,
    required String conflict,
    String? sha256,
    String? clientTaskId,
  });

  Future<UploadTaskRecord> uploadTask(String uploadId);

  Future<UploadPage> uploadPage({int page, int pageSize});

  /// One chunk PUT attempt.  Throws [UploadTaskGone] on 404, [UploadPaused] when
  /// [cancelled] fired, and never retries by itself.
  ///
  /// [onSendProgress] reports bytes sent for this chunk only, so the engine can
  /// show a responsive bar inside a large 16 MiB chunk.
  Future<void> sendUploadChunk({
    required String uploadId,
    required int index,
    required Uint8List bytes,
    required UploadCancellationToken cancelled,
    String? digest,
    void Function(int sent, int total)? onSendProgress,
  });

  Future<Map<String, dynamic>> completeUpload(String uploadId);

  Future<void> cancelUpload(String uploadId);

  Future<void> discardUploadRecovery(String uploadId);

  Future<void> retryUpload(String uploadId);
}
