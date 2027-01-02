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
  int get schemaVersion => 10;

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
      await _createQueueIndexes();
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
      if (from < 10) await _createQueueIndexes();
    },
  );

  Future<void> _createQueueIndexes() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS upload_targets(task_key TEXT PRIMARY KEY,payload TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS upload_queue_status ON upload_entries(status,created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS download_queue_status ON offline_entries(status,updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS transfer_owner ON transfer_contexts(server,kind,task_key)',
    );
  }

  /// Metadata only: neither checkpoints nor context payloads enter a summary.
  Future<List<Map<String, dynamic>>> transferQueueMetadata() async =>
      (await customSelect('''
        SELECT 'upload' AS kind,u.key AS task_key,u.status,u.size_bytes AS size,
          u.bytes_sent AS done,c.server,c.account,c.cellular,c.scheduler_id
        FROM upload_entries u LEFT JOIN transfer_contexts c ON c.kind='upload' AND c.task_key=u.key
        UNION ALL
        SELECT 'download',d.video_id,d.status,COALESCE(d.total_bytes,0),d.bytes_downloaded,
          c.server,c.account,c.cellular,c.scheduler_id
        FROM offline_entries d LEFT JOIN transfer_contexts c ON c.kind='download' AND c.task_key=d.video_id
        LEFT JOIN hidden_download_history h ON h.task_key=d.video_id WHERE h.task_key IS NULL
      ''').get()).map((r) => r.data).toList();

  Future<void> saveUploadTarget(
    String key,
    Map<String, dynamic> value,
  ) => customStatement(
    'INSERT INTO upload_targets(task_key,payload) VALUES(?,?) ON CONFLICT(task_key) DO UPDATE SET payload=excluded.payload',
    [key, jsonEncode(value)],
  );
  Future<Map<String, dynamic>?> uploadTarget(String key) async {
    final row = await customSelect(
      'SELECT payload FROM upload_targets WHERE task_key=?',
      variables: [Variable(key)],
    ).getSingleOrNull();
    return row == null
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(row.read<String>('payload')) as Map,
          );
  }

  Future<Map<String, Map<String, dynamic>>> transferContexts() async => {
    for (final r in await customSelect(
      'SELECT kind,task_key,server,account,cellular,scheduler_id FROM transfer_contexts',
    ).get())
      '${r.data['kind']}:${r.data['task_key']}': r.data,
  };

  Future<void> prepareSchedulerContexts(
    String server, {
    required bool uidt,
  }) => transaction(() async {
    await customStatement(
      "INSERT OR IGNORE INTO transfer_contexts(kind,task_key,server) SELECT 'upload',key,? FROM upload_entries WHERE status NOT IN ('received','completed','cancelled','paused','failed')",
      [server],
    );
    await customStatement(
      "INSERT OR IGNORE INTO transfer_contexts(kind,task_key,server) SELECT 'download',video_id,? FROM offline_entries WHERE status NOT IN ('completed','cancelled','paused','failed','missing')",
      [server],
    );
    final wifi = uidt ? 'uidt:4816' : 'work:transfer_wifi';
    final cellular = uidt ? 'uidt:4817' : 'work:transfer_cellular';
    await customStatement(
      'UPDATE transfer_contexts SET scheduler_id=CASE WHEN cellular=1 THEN ? ELSE ? END WHERE scheduler_id IS NOT CASE WHEN cellular=1 THEN ? ELSE ? END',
      [cellular, wifi, cellular, wifi],
    );
  });

  Future<void> applyTransferStatuses(
    List<(String, String, String, String?)> changes,
  ) => transaction(() async {
    // Group homogeneous updates; each chunk has a fixed upper bound and notifies
    // Drift once at commit instead of once per row during a network transition.
    final groups = <(String, String, String?), List<String>>{};
    for (final (kind, key, status, error) in changes) {
      (groups[(kind, status, error)] ??= []).add(key);
    }
    for (final entry in groups.entries) {
      final (kind, status, error) = entry.key;
      final table = kind == 'upload' ? 'upload_entries' : 'offline_entries';
      final keyColumn = kind == 'upload' ? 'key' : 'video_id';
      for (var offset = 0; offset < entry.value.length; offset += 200) {
        final keys = entry.value.skip(offset).take(200).toList();
        final placeholders = List.filled(keys.length, '?').join(',');
        await customUpdate(
          'UPDATE $table SET status=?,error=?,updated_at=? WHERE $keyColumn IN ($placeholders)',
          variables: [
            Variable(status),
            Variable<String>(error),
            Variable(DateTime.now().millisecondsSinceEpoch ~/ 1000),
            ...keys.map(Variable.new),
          ],
          updates: {if (kind == 'upload') uploadEntries else offlineEntries},
        );
        await customStatement(
          'UPDATE transfer_contexts SET interruption=? WHERE kind=? AND task_key IN ($placeholders)',
          [status == 'queued' ? null : status, kind, ...keys],
        );
      }
    }
  });

  Future<List<OfflineEntry>> ownedDownloads(String? server) async {
    if (server == null) return [];
    final rows = await customSelect(
      "SELECT d.* FROM offline_entries d JOIN transfer_contexts c ON c.kind='download' AND c.task_key=d.video_id WHERE c.server=? ORDER BY d.updated_at DESC,d.video_id",
      variables: [Variable(server)],
      readsFrom: {offlineEntries},
    ).get();
    return rows.map((r) => offlineEntries.map(r.data)).toList();
  }

  /// A stable metadata page. The worker supplies its epoch/revision so clients
  /// can restart a cursor after queue changes without losing any durable rows.
  Future<Map<String, dynamic>> taskPage(
    String? server, {
    String kind = 'upload',
    String filter = 'all',
    int offset = 0,
    int limit = 100,
  }) async {
    if (server == null) return {'items': <Object>[], 'total': 0, 'next': null};
    final upload = kind == 'upload';
    final table = upload ? 'upload_entries' : 'offline_entries';
    final key = upload ? 'key' : 'video_id';
    const failed = "('failed','schedule_failed','error','missing')";
    const history = "('completed','cancelled')";
    final predicate = switch (filter) {
      'failed' => 't.status IN $failed',
      'history' => 't.status IN $history',
      'active' => 't.status NOT IN $failed AND t.status NOT IN $history',
      _ => '1=1',
    };
    final from =
        "FROM $table t JOIN transfer_contexts c ON c.kind=? AND c.task_key=t.$key WHERE c.server=? AND c.account='admin' AND $predicate ${upload ? '' : 'AND NOT EXISTS (SELECT 1 FROM hidden_download_history h WHERE h.task_key=t.video_id)'}";
    final total = (await customSelect(
      'SELECT COUNT(*) AS n $from',
      variables: [Variable(kind), Variable(server)],
    ).getSingle()).read<int>('n');
    final columns = upload
        ? uploadEntries.$columns
              .map(
                (c) => c.$name == 'received_json'
                    ? "'[]' AS received_json"
                    : 't."${c.$name}"',
              )
              .join(',')
        : 't.*';
    final start = offset.clamp(0, total);
    final rows = await customSelect(
      "SELECT $columns $from ORDER BY CASE WHEN t.status IN ('uploading','downloading','preparing','hashing','creating','verifying','received') THEN 0 WHEN t.status='queued' THEN 1 ELSE 2 END,t.rowid DESC LIMIT ? OFFSET ?",
      variables: [
        Variable(kind),
        Variable(server),
        Variable(limit.clamp(1, 100)),
        Variable(start),
      ],
    ).get();
    return {
      'items': rows
          .map(
            (r) => upload
                ? uploadEntries.map(r.data).toJson()
                : offlineEntries.map(r.data).toJson(),
          )
          .toList(),
      'historyTotal': upload
          ? (await customSelect(
              'SELECT COUNT(*) AS n FROM client_upload_history WHERE server=? AND ${_historyPredicate(filter)}',
              variables: [Variable(server)],
            ).getSingle()).read<int>('n')
          : 0,
      'total': total,
      'next': start + rows.length < total ? start + rows.length : null,
    };
  }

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

  String _historyPredicate(String filter) => switch (filter) {
    'failed' =>
      "json_extract(payload,'\$.status') IN ('failed','schedule_failed','error','missing')",
    'history' =>
      "json_extract(payload,'\$.status') IN ('completed','cancelled')",
    'active' =>
      "json_extract(payload,'\$.status') NOT IN ('completed','cancelled','failed','schedule_failed','error','missing')",
    _ => '1=1',
  };
  Future<List<Map<String, dynamic>>> cachedClientUploads(
    String server, {
    int? limit,
    String filter = 'all',
  }) async =>
      (await customSelect(
            'SELECT payload FROM client_upload_history WHERE server=? AND ${_historyPredicate(filter)} ORDER BY rowid DESC ${limit == null ? "" : "LIMIT ?"}',
            variables: [Variable(server), if (limit != null) Variable(limit)],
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
    final owned = await customSelect(
      "SELECT 1 FROM client_upload_owners WHERE server=? AND upload_id=? UNION ALL SELECT 1 FROM upload_entries u JOIN transfer_contexts c ON c.kind='upload' AND c.task_key=u.key WHERE c.server=? AND u.upload_id=? LIMIT 1",
      variables: [
        Variable(server),
        Variable('${value['id']}'),
        Variable(server),
        Variable('${value['id']}'),
      ],
    ).get();
    if (owned.isEmpty) return;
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
      final byKey = {for (final row in previous) row['task_key']: row};
      final keys = byKey.keys.toSet();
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
        byKey.clear();
      }
      for (final row in items) {
        final key = '${row['task_key']}';
        final old = byKey[key];
        if (old != null &&
            old['size'] == row['size'] &&
            old['done'] == row['done'] &&
            old['status'] == row['status'])
          continue;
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

  Future<List<UploadEntry>> uploadQueue({
    bool pendingOnly = false,
    bool lightweight = false,
  }) async {
    final columns = uploadEntries.$columns
        .map(
          (c) => lightweight && c.$name == 'received_json'
              ? "'[]' AS received_json"
              : '"${c.$name}"',
        )
        .join(',');
    final rows = await customSelect(
      'SELECT $columns FROM upload_entries ${pendingOnly ? "WHERE status NOT IN ('received','completed','cancelled','paused','failed')" : ''} ORDER BY created_at,rowid',
    ).get();
    return rows.map((r) => uploadEntries.map(r.data)).toList();
  }

  Future<List<OfflineEntry>> downloadQueue({bool pendingOnly = false}) =>
      (select(offlineEntries)
            ..where(
              (r) => pendingOnly
                  ? r.status.isNotIn(const [
                      'completed',
                      'cancelled',
                      'paused',
                      'failed',
                      'missing',
                    ])
                  : const Constant(true),
            )
            ..orderBy([(r) => OrderingTerm.asc(r.updatedAt)]))
          .get();

  Future<UploadEntry?> uploadFor(String key) => (select(
    uploadEntries,
  )..where((row) => row.key.equals(key))).getSingleOrNull();

  Future<void> saveUpload(UploadEntriesCompanion value) =>
      into(uploadEntries).insertOnConflictUpdate(value);

  Future<void> removeUpload(String key) => transaction(() async {
    await (delete(uploadEntries)..where((row) => row.key.equals(key))).go();
    await customStatement('DELETE FROM upload_targets WHERE task_key=?', [key]);
  });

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
