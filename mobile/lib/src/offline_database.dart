import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'offline_database.g.dart';

class OfflineEntries extends Table {
  TextColumn get videoId => text()();
  TextColumn get title => text()();
  TextColumn get localPath => text()();
  TextColumn get partialPath => text().nullable()();
  IntColumn get bytesDownloaded => integer().withDefault(const Constant(0))();
  IntColumn get totalBytes => integer().nullable()();
  TextColumn get status => text().withDefault(const Constant('queued'))();
  TextColumn get error => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {videoId};
}

/// A device upload that survives an app restart.
///
/// Holding the queue only in memory meant a killed process silently lost every
/// unfinished upload while the server kept reserving its staging space until the
/// incomplete-upload expiry.
class UploadEntries extends Table {
  /// Local queue key; stable before the server has assigned an upload id.
  TextColumn get key => text()();
  TextColumn get uploadId => text().nullable()();
  TextColumn get sourceId => text()();
  TextColumn get filename => text()();

  /// Staged payload inside the app support directory, empty until adopted.
  TextColumn get localPath => text().withDefault(const Constant(''))();

  /// Where the picker left the selected file, so an interrupted enqueue can be
  /// adopted again after a restart instead of asking for a re-selection.
  TextColumn get sourcePath => text().withDefault(const Constant(''))();
  IntColumn get sizeBytes => integer()();
  IntColumn get chunkSize => integer().withDefault(const Constant(0))();
  IntColumn get totalChunks => integer().withDefault(const Constant(0))();
  TextColumn get receivedJson => text().withDefault(const Constant('[]'))();
  IntColumn get bytesSent => integer().withDefault(const Constant(0))();
  TextColumn get status => text().withDefault(const Constant('queued'))();
  TextColumn get conflict => text().withDefault(const Constant('rename'))();
  TextColumn get relativePath => text().withDefault(const Constant(''))();
  TextColumn get error => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DriftDatabase(tables: [OfflineEntries, UploadEntries])
final class OfflineDatabase extends _$OfflineDatabase {
  OfflineDatabase([QueryExecutor? executor])
    : super(
        executor ??
            driftDatabase(
              name: 'imagefind_offline',
              native: DriftNativeOptions(
                setup: (database) {
                  database.execute('PRAGMA busy_timeout = 5000');
                  database.execute('PRAGMA journal_mode = WAL');
                  database.execute('PRAGMA synchronous = FULL');
                },
              ),
            ),
      );

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
      await _createTransferContexts();
    },
    onUpgrade: (migrator, from, to) async {
      // Version 1 shipped only the offline download table; existing installs
      // must keep those rows.
      if (from < 2) await migrator.createTable(uploadEntries);
      if (from < 3) await _createTransferContexts();
    },
  );

  Future<void> _createTransferContexts() => customStatement('''
    CREATE TABLE IF NOT EXISTS transfer_contexts (
      kind TEXT NOT NULL, task_key TEXT NOT NULL, server TEXT NOT NULL,
      account TEXT NOT NULL DEFAULT 'admin', cellular INTEGER NOT NULL DEFAULT 0,
      payload TEXT NOT NULL DEFAULT '{}', validator TEXT NOT NULL DEFAULT '{}',
      interruption TEXT, scheduler_id TEXT,
      PRIMARY KEY (kind, task_key)
    )
  ''');

  Future<Map<String, dynamic>?> transferContext(String kind, String key) async {
    final row = await customSelect(
      'SELECT * FROM transfer_contexts WHERE kind = ? AND task_key = ?',
      variables: [Variable(kind), Variable(key)],
    ).getSingleOrNull();
    return row?.data;
  }

  Future<void> bindTransfer(
    String kind,
    String key,
    String server, {
    bool cellular = false,
    String payload = '{}',
  }) => customStatement(
    'INSERT OR IGNORE INTO transfer_contexts '
    '(kind, task_key, server, cellular, payload) VALUES (?, ?, ?, ?, ?)',
    [kind, key, server, cellular ? 1 : 0, payload],
  );

  Future<void> updateTransfer(
    String kind,
    String key, {
    bool? cellular,
    String? payload,
    String? validator,
    String? interruption,
    String? schedulerId,
  }) async {
    final fields = <String, Object?>{
      if (cellular != null) 'cellular': cellular ? 1 : 0,
      'payload': ?payload,
      'validator': ?validator,
      'interruption': interruption,
      'scheduler_id': ?schedulerId,
    };
    await customStatement(
      'UPDATE transfer_contexts SET ${fields.keys.map((k) => '$k = ?').join(', ')} '
      'WHERE kind = ? AND task_key = ?',
      [...fields.values, kind, key],
    );
  }

  Future<void> removeTransfer(String kind, String key) => customStatement(
    'DELETE FROM transfer_contexts WHERE kind = ? AND task_key = ?',
    [kind, key],
  );

  Stream<List<OfflineEntry>> watchDownloads() => (select(
    offlineEntries,
  )..orderBy([(row) => OrderingTerm.desc(row.updatedAt)])).watch();

  Future<void> saveDownload(OfflineEntriesCompanion value) =>
      into(offlineEntries).insertOnConflictUpdate(value);

  Future<void> removeDownload(String videoId) => (delete(
    offlineEntries,
  )..where((row) => row.videoId.equals(videoId))).go();

  Future<void> setDownloadStatus(
    String videoId,
    String status, {
    String? error,
  }) => (update(offlineEntries)..where((row) => row.videoId.equals(videoId)))
      .write(
        OfflineEntriesCompanion(
          status: Value(status),
          error: Value(error),
          updatedAt: Value(DateTime.now()),
        ),
      );

  Future<OfflineEntry?> downloadFor(String videoId) => (select(
    offlineEntries,
  )..where((row) => row.videoId.equals(videoId))).getSingleOrNull();

  /// Queue order: oldest enqueue first, so the worker is FIFO.
  Stream<List<UploadEntry>> watchUploads() => (select(
    uploadEntries,
  )..orderBy([(row) => OrderingTerm.asc(row.createdAt)])).watch();

  Future<List<UploadEntry>> uploadQueue() => (select(
    uploadEntries,
  )..orderBy([(row) => OrderingTerm.asc(row.createdAt)])).get();

  Future<UploadEntry?> uploadFor(String key) => (select(
    uploadEntries,
  )..where((row) => row.key.equals(key))).getSingleOrNull();

  Future<void> saveUpload(UploadEntriesCompanion value) =>
      into(uploadEntries).insertOnConflictUpdate(value);

  Future<void> removeUpload(String key) =>
      (delete(uploadEntries)..where((row) => row.key.equals(key))).go();

  /// Rows the engine must reconcile on startup or resume.
  Future<List<UploadEntry>> resumableUploads() =>
      (select(uploadEntries)
            ..where(
              (row) => row.status.isIn(const [
                'queued',
                'preparing',
                'uploading',
                'verifying',
                'paused',
              ]),
            )
            ..orderBy([(row) => OrderingTerm.asc(row.createdAt)]))
          .get();

  /// Completed hand-offs are owned by the server; drop the local bookkeeping.
  Future<int> removeFinishedUploads() => (delete(
    uploadEntries,
  )..where((row) => row.status.isIn(const ['handed_off']))).go();
}
