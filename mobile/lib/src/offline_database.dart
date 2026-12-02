import 'dart:convert';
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
  int get schemaVersion => 9;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
      await _createTransferContexts();
      await _createProgressLedger();
      await _createHiddenHistory();
      await _createCatalog();
      await _createCatalogViews();
      await _createDownloadScopes();
    },
    onUpgrade: (migrator, from, to) async {
      // Version 1 shipped only the offline download table; existing installs
      // must keep those rows.
      if (from < 2) await migrator.createTable(uploadEntries);
      if (from < 3) await _createTransferContexts();
      if (from < 4) await _createProgressLedger();
      if (from < 5) await _createHiddenHistory();
      if (from < 6) await _createCatalog();
      if (from < 7) await _createCatalogViews();
      if (from < 8) await _createHiddenHistory();
      if (from < 9) await _createDownloadScopes();
    },
  );

  Future<void> _createDownloadScopes() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS scoped_downloads (scope TEXT NOT NULL, video_id TEXT NOT NULL, payload TEXT NOT NULL, context TEXT, hidden INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(scope,video_id))',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS active_download_scope (id INTEGER PRIMARY KEY CHECK(id=1), scope TEXT NOT NULL)',
    );
  }

  /// The original table remains the active server projection for existing
  /// workers and watchers. Archived rows have a composite identity and are
  /// restored atomically, preserving legacy files and generated Drift types.
  Future<void> switchDownloadScope(
    String previous,
    String next, {
    String? endpoint,
    bool Function()? stillCurrent,
  }) => transaction(() async {
    void checkCurrent() {
      if (stillCurrent != null && !stillCurrent())
        throw StateError('Superseded server switch');
    }

    checkCurrent();
    await _createDownloadScopes();
    final saved = await customSelect(
      'SELECT scope FROM active_download_scope WHERE id=1',
    ).getSingleOrNull();
    final current = saved?.read<String>('scope') ?? previous;
    if (current != next) {
      await customStatement('DELETE FROM scoped_downloads WHERE scope=?', [
        current,
      ]);
      final rows = await customSelect('SELECT * FROM offline_entries').get();
      for (final row in rows) {
        final id = row.read<String>('video_id');
        final context = await transferContext('download', id);
        await customStatement(
          'INSERT INTO scoped_downloads(scope,video_id,payload,context,hidden) VALUES(?,?,?,?,?) ON CONFLICT(scope,video_id) DO UPDATE SET payload=excluded.payload,context=excluded.context,hidden=excluded.hidden',
          [
            current,
            id,
            jsonEncode(row.data),
            context == null ? null : jsonEncode(context),
            (await customSelect(
                  'SELECT 1 FROM hidden_download_history WHERE task_key=?',
                  variables: [Variable(id)],
                ).get()).isEmpty
                ? 0
                : 1,
          ],
        );
      }
      await customStatement('DELETE FROM offline_entries');
      await customStatement('DELETE FROM hidden_download_history');
      await customStatement(
        "DELETE FROM transfer_contexts WHERE kind='download'",
      );
      final archived = await customSelect(
        'SELECT video_id,payload,context,hidden FROM scoped_downloads WHERE scope=?',
        variables: [Variable(next)],
      ).get();
      for (final row in archived) {
        final value = Map<String, dynamic>.from(
          jsonDecode(row.read<String>('payload')) as Map,
        );
        final fields = value.keys.map((key) => '"$key"').join(',');
        await customStatement(
          'INSERT INTO offline_entries($fields) VALUES(${List.filled(value.length, '?').join(',')})',
          value.values.toList(),
        );
        if (row.read<int>('hidden') == 1)
          await hideDownloadHistory(row.read<String>('video_id'));
        final encoded = row.readNullable<String>('context');
        if (encoded != null) {
          final context = Map<String, dynamic>.from(jsonDecode(encoded) as Map);
          if (endpoint != null) context['server'] = endpoint;
          final columns = context.keys.map((key) => '"$key"').join(',');
          await customStatement(
            'INSERT OR REPLACE INTO transfer_contexts($columns) VALUES(${List.filled(context.length, '?').join(',')})',
            context.values.toList(),
          );
        }
      }
    }
    await customStatement(
      'INSERT INTO active_download_scope(id,scope) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET scope=excluded.scope',
      [next],
    );
    checkCurrent();
  });

  Future<void> moveServerEndpoint(String old, String endpoint) =>
      transaction(() async {
        await customStatement(
          'UPDATE transfer_contexts SET server=? WHERE server=?',
          [endpoint, old],
        );
        for (final table in [
          'client_upload_history',
          'client_upload_owners',
          'transfer_progress',
        ]) {
          await customStatement(
            'UPDATE OR REPLACE $table SET server=? WHERE server=?',
            [endpoint, old],
          );
        }
      });

  Future<void> _createCatalogViews() => customStatement(
    'CREATE TABLE IF NOT EXISTS offline_views (namespace TEXT NOT NULL, cache_key TEXT NOT NULL, payload TEXT NOT NULL, saved_at INTEGER NOT NULL, PRIMARY KEY(namespace,cache_key))',
  );

  Future<void> _createCatalog() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS offline_catalog (namespace TEXT NOT NULL, video_id TEXT NOT NULL, payload TEXT NOT NULL, saved_at INTEGER NOT NULL, PRIMARY KEY(namespace,video_id))',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS playback_outbox (namespace TEXT NOT NULL, video_id TEXT NOT NULL, event_id TEXT NOT NULL, baseline TEXT, position_ms INTEGER NOT NULL, completed INTEGER NOT NULL, PRIMARY KEY(namespace,video_id))',
    );
  }

  Future<void> _createHiddenHistory() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS client_upload_history (server TEXT NOT NULL, upload_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(server,upload_id))',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS hidden_download_history (task_key TEXT PRIMARY KEY)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS upload_history_links (upload_id TEXT PRIMARY KEY, task_key TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS client_upload_owners (server TEXT NOT NULL, upload_id TEXT NOT NULL, task_key TEXT NOT NULL, PRIMARY KEY(server,upload_id))',
    );
    await customStatement(
      "INSERT OR IGNORE INTO client_upload_owners(server,upload_id,task_key) SELECT c.server,h.upload_id,h.task_key FROM upload_history_links h JOIN transfer_contexts c ON c.kind='upload' AND c.task_key=h.task_key",
    );
  }

  Future<List<String>> localUploadIds(String server) async {
    final rows = await customSelect(
      "SELECT h.upload_id AS id FROM client_upload_owners h WHERE h.server=? UNION SELECT u.upload_id AS id FROM upload_entries u JOIN transfer_contexts c ON c.task_key=u.key AND c.kind='upload' WHERE c.server=? AND u.upload_id IS NOT NULL",
      variables: [Variable(server), Variable(server)],
    ).get();
    return rows.map((r) => r.read<String>('id')).toList();
  }

  Future<List<Map<String, dynamic>>> cachedClientUploads(String server) async =>
      (await customSelect(
            'SELECT payload FROM client_upload_history WHERE server=?',
            variables: [Variable(server)],
          ).get())
          .map(
            (r) => Map<String, dynamic>.from(
              jsonDecode(r.read<String>('payload')) as Map,
            ),
          )
          .toList();

  Future<void> cacheClientUpload(
    String server,
    Map<String, dynamic> value,
  ) async {
    if (!(await localUploadIds(server)).contains(value['id'])) return;
    await customStatement(
      'INSERT INTO client_upload_history(server,upload_id,payload) VALUES(?,?,?) ON CONFLICT(server,upload_id) DO UPDATE SET payload=excluded.payload',
      [server, value['id'], jsonEncode(value)],
    );
  }

  Future<Set<String>> localTransferKeys(
    String server,
    String kind,
  ) async => (await customSelect(
    'SELECT task_key FROM transfer_contexts WHERE server=? AND kind=? AND account=?',
    variables: [Variable(server), Variable(kind), Variable('admin')],
  ).get()).map((r) => r.read<String>('task_key')).toSet();

  Future<void> linkUploadHistory(String uploadId, String key) async {
    final context = await transferContext('upload', key);
    if (context?['server'] is String) {
      await customStatement(
        'INSERT OR REPLACE INTO client_upload_owners(server,upload_id,task_key) VALUES(?,?,?)',
        [context!['server'], uploadId, key],
      );
    }
    await customStatement(
      'INSERT OR REPLACE INTO upload_history_links(upload_id,task_key) VALUES(?,?)',
      [uploadId, key],
    );
  }

  Future<void> clearLinkedUploadHistory(
    String uploadId, {
    String? server,
  }) async {
    final scope = server == null ? '' : ' AND server=?';
    final args = [uploadId, ?server];
    final rows = await customSelect(
      'SELECT task_key FROM client_upload_owners WHERE upload_id=?$scope',
      variables: [Variable(uploadId), if (server != null) Variable(server)],
    ).get();
    for (final row in rows) {
      final key = row.read<String>('task_key');
      await removeProgress('upload', key);
      await removeTransfer('upload', key);
      await customStatement(
        'DELETE FROM upload_history_links WHERE upload_id=? AND task_key=?',
        [uploadId, key],
      );
    }
    await customStatement(
      'DELETE FROM client_upload_history WHERE upload_id=?$scope',
      args,
    );
    await customStatement(
      'DELETE FROM client_upload_owners WHERE upload_id=?$scope',
      args,
    );
  }

  Stream<Set<String>> watchHiddenDownloadHistory() =>
      customSelect(
        'SELECT task_key FROM hidden_download_history',
        readsFrom: {offlineEntries},
      ).watch().map(
        (rows) => rows.map((row) => row.read<String>('task_key')).toSet(),
      );

  Future<void> hideDownloadHistory(String key, {bool hidden = true}) async {
    await transaction(() async {
      if (hidden) {
        final row = await downloadFor(key);
        if (row == null ||
            !{'completed', 'failed', 'cancelled'}.contains(row.status)) {
          throw StateError('只能清理已结束的任务记录');
        }
        await customStatement(
          'INSERT OR IGNORE INTO hidden_download_history(task_key) VALUES(?)',
          [key],
        );
        await removeProgress('download', key);
      } else {
        await customStatement(
          'DELETE FROM hidden_download_history WHERE task_key=?',
          [key],
        );
      }
      notifyUpdates({TableUpdate.onTable(offlineEntries)});
    });
  }

  Future<void> removeProgress(String kind, String key) => customStatement(
    'DELETE FROM transfer_progress WHERE kind=? AND task_key=?',
    [kind, key],
  );

  Future<void> _createProgressLedger() => customStatement('''
    CREATE TABLE IF NOT EXISTS transfer_progress (
      server TEXT NOT NULL, kind TEXT NOT NULL, task_key TEXT NOT NULL,
      size INTEGER NOT NULL, done INTEGER NOT NULL, status TEXT NOT NULL,
      PRIMARY KEY(server, kind, task_key)
    )
  ''');

  Future<List<Map<String, dynamic>>> progressBatch(
    String server,
    String kind,
  ) async => (await customSelect(
    'SELECT * FROM transfer_progress WHERE server=? AND kind=?',
    variables: [Variable(server), Variable(kind)],
  ).get()).map((row) => row.data).toList();

  Future<void> syncProgressBatch(
    String server,
    String kind,
    List<Map<String, dynamic>> items,
  ) async {
    await transaction(() async {
      final previous = await progressBatch(server, kind);
      final keys = previous.map((row) => row['task_key']).toSet();
      bool terminal(String status) => {
        'completed',
        'received',
        'failed',
        'cancelled',
        'schedule_failed',
      }.contains(status);
      if (previous.isNotEmpty &&
          previous.every((row) => terminal('${row['status']}')) &&
          items.any(
            (row) =>
                !terminal('${row['status']}') &&
                !keys.contains(row['task_key']),
          )) {
        await customStatement(
          'DELETE FROM transfer_progress WHERE server=? AND kind=?',
          [server, kind],
        );
        keys.clear();
      }
      for (final row in items) {
        final key = '${row['task_key']}';
        if (row['status'] == 'cancelled') {
          await customStatement(
            'DELETE FROM transfer_progress WHERE server=? AND kind=? AND task_key=?',
            [server, kind, key],
          );
        } else if (keys.contains(key) || !terminal('${row['status']}')) {
          await customStatement(
            'INSERT INTO transfer_progress(server,kind,task_key,size,done,status) VALUES(?,?,?,?,?,?) '
            'ON CONFLICT(server,kind,task_key) DO UPDATE SET size=excluded.size,done=excluded.done,status=excluded.status',
            [server, kind, key, row['size'], row['done'], row['status']],
          );
        }
      }
    });
  }

  Future<void> finishUploadProgress(
    String key,
    int size, {
    required bool completed,
  }) async {
    if (completed) {
      await customStatement(
        "UPDATE transfer_progress SET done=?,size=?,status='received' WHERE kind='upload' AND task_key=?",
        [size, size, key],
      );
    } else {
      await customStatement(
        "DELETE FROM transfer_progress WHERE kind='upload' AND task_key=?",
        [key],
      );
    }
  }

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
