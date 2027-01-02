import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'task_view.dart';

class QueueStore {
  QueueStore(this.db) {
    db.execute('PRAGMA journal_mode=WAL');
    db.execute('PRAGMA synchronous=FULL');
    db.execute('PRAGMA busy_timeout=5000');
    db.execute(
      'CREATE TABLE IF NOT EXISTS tasks (id TEXT PRIMARY KEY, payload TEXT NOT NULL)',
    );
    db.execute(
      'CREATE TABLE IF NOT EXISTS queue_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    db.execute(
      'CREATE TABLE IF NOT EXISTS cleanup_outbox (id TEXT PRIMARY KEY, payload TEXT NOT NULL)',
    );
    final columns = db
        .select('PRAGMA table_info(tasks)')
        .map((r) => r['name'])
        .toSet();
    for (final column in [
      'status',
      'parent_id',
      'round_id',
      'view_json',
      'server',
      'cloud_account',
    ]) {
      if (!columns.contains(column))
        db.execute('ALTER TABLE tasks ADD COLUMN $column TEXT');
    }
    if (setting('projection_version') != '2') {
      db.execute('UPDATE tasks SET view_json=NULL');
    }
    // Restartable migration: each bounded transaction retains the exact payload.
    while (true) {
      final batch = db.select(
        'SELECT id,payload FROM tasks WHERE view_json IS NULL LIMIT 200',
      );
      if (batch.isEmpty) break;
      transaction(() {
        for (final row in batch) {
          final task = Map<String, dynamic>.from(
            jsonDecode(row['payload'] as String) as Map,
          );
          _index(task);
        }
      });
    }
    setSetting('projection_version', '2');
    db.execute('CREATE INDEX IF NOT EXISTS tasks_status ON tasks(status)');
    db.execute('CREATE INDEX IF NOT EXISTS tasks_parent ON tasks(parent_id)');
    db.execute(
      "CREATE INDEX IF NOT EXISTS tasks_cleanup ON tasks(id) WHERE status='deleting' OR json_extract(view_json,'\$.history_hidden')=1 OR json_extract(view_json,'\$.cleanup_pending')=1",
    );
    db.execute('CREATE INDEX IF NOT EXISTS tasks_round ON tasks(round_id)');
    db.execute(
      'CREATE INDEX IF NOT EXISTS tasks_owner ON tasks(server,cloud_account,status)',
    );
    db.execute(
      "CREATE INDEX IF NOT EXISTS tasks_pending ON tasks(id) WHERE status NOT IN ('completed','registered','deduplicated','cancelled','deleting','paused','failed','partial_failed')",
    );
    dirtyParents.addAll(
      db
          .select(
            'SELECT DISTINCT parent_id FROM tasks WHERE parent_id IS NOT NULL',
          )
          .map((r) => r['parent_id'] as String),
    );
  }
  final Database db;
  int revision = 0;
  int structureRevision = 0;
  final changed = <String>{};
  final dirtyParents = <String>{};
  final Map<String, Map<String, dynamic>> _views = {};
  final _sequences = <String, int>{};
  int sequence(String id) => _sequences[id] ?? 0;
  bool _viewsLoaded = false;
  void _index(Map<String, dynamic> row) => db.execute(
    'UPDATE tasks SET status=?,parent_id=?,round_id=?,view_json=?,server=?,cloud_account=? WHERE id=?',
    [
      row['status'],
      row['file_parent'] ?? row['archive_parent'],
      row['round_id'],
      jsonEncode(taskView(row)),
      row['server'],
      row['cloud_account'],
      row['id'],
    ],
  );

  Iterable<Map<String, dynamic>> get views {
    if (!_viewsLoaded) {
      for (final row in db.select(
        'SELECT id,rowid AS sequence,view_json FROM tasks ORDER BY rowid DESC',
      )) {
        _sequences[row['id'] as String] = row['sequence'] as int;
        _views[row['id'] as String] = Map<String, dynamic>.from(
          jsonDecode(row['view_json'] as String) as Map,
        );
      }
      _viewsLoaded = true;
    }
    return _views.values;
  }

  Map<String, dynamic>? view(String id) {
    if (!_viewsLoaded) {
      views;
    }
    return _views[id];
  }

  List<Map<String, dynamic>> _query(
    String where, [
    List<Object?> args = const [],
  ]) => db
      .select('SELECT payload FROM tasks WHERE $where ORDER BY rowid', args)
      .map(
        (r) => Map<String, dynamic>.from(
          jsonDecode(r['payload'] as String) as Map,
        ),
      )
      .toList();
  List<Map<String, dynamic>> pending() => _query(
    "status NOT IN ('completed','registered','deduplicated','cancelled','deleting','paused','failed','partial_failed')",
  );
  List<Map<String, dynamic>> children(String id) => _query('parent_id=?', [id]);
  List<Map<String, dynamic>> cleanupPending() => _query(
    "status='deleting' OR json_extract(view_json,'\$.history_hidden')=1 OR json_extract(view_json,'\$.cleanup_pending')=1",
  );
  List<Map<String, dynamic>> paused() => _query(
    "status='paused' AND json_extract(view_json,'\$.resume_pending')=1",
  );
  List<Map<String, dynamic>> childViews(String id) => db
      .select('SELECT view_json FROM tasks WHERE parent_id=?', [id])
      .map(
        (r) => Map<String, dynamic>.from(
          jsonDecode(r['view_json'] as String) as Map,
        ),
      )
      .toList();
  List<Map<String, dynamic>> pendingViews() => db
      .select(
        "SELECT view_json FROM tasks WHERE status NOT IN ('completed','registered','deduplicated','cancelled','deleting','paused','failed','partial_failed') ORDER BY rowid",
      )
      .map(
        (r) => Map<String, dynamic>.from(
          jsonDecode(r['view_json'] as String) as Map,
        ),
      )
      .toList();
  Iterable<Map<String, dynamic>> importParents() => _iterate(
    "status NOT IN ('cancelled','deleting') AND json_type(payload,'\$.file_import_entries')='array' AND json_type(payload,'\$.file_import_directories')='object'",
  );
  Iterable<Map<String, dynamic>> _iterate(String predicate) sync* {
    final ids = db.select(
      'SELECT id FROM tasks WHERE $predicate ORDER BY rowid',
    );
    for (final r in ids) {
      final row = get(r['id'] as String);
      if (row != null) yield row;
    }
  }

  int _mediaCursor = 0;
  List<Map<String, dynamic>> mediaPending() {
    const predicate =
        "status IN ('registered','deduplicated') AND json_extract(view_json,'\$.registration_id') IS NOT NULL AND (json_extract(view_json,'\$.organization_status') IS NOT 'completed' OR json_extract(view_json,'\$.receipt_needs_verification')=1 OR json_extract(view_json,'\$.media_status') IS NULL OR json_extract(view_json,'\$.media_status') NOT IN ('completed','ready','indexed','failed'))";
    var rows = db.select(
      'SELECT rowid AS cursor,payload FROM tasks WHERE $predicate AND rowid>? ORDER BY rowid LIMIT 16',
      [_mediaCursor],
    );
    if (rows.isEmpty && _mediaCursor != 0) {
      _mediaCursor = 0;
      rows = db.select(
        'SELECT rowid AS cursor,payload FROM tasks WHERE $predicate ORDER BY rowid LIMIT 16',
      );
    }
    if (rows.isNotEmpty) _mediaCursor = rows.last['cursor'] as int;
    return rows
        .map(
          (r) => Map<String, dynamic>.from(
            jsonDecode(r['payload'] as String) as Map,
          ),
        )
        .toList();
  }

  String? setting(String key) =>
      db.select('SELECT value FROM queue_settings WHERE key=?', [
            key,
          ]).firstOrNull?['value']
          as String?;
  void setSetting(String key, String value) => db.execute(
    'INSERT INTO queue_settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
    [key, value],
  );
  static Future<QueueStore> open() async {
    final folder = await getApplicationSupportDirectory();
    await folder.create(recursive: true);
    return QueueStore(sqlite3.open('${folder.path}/direct-transfers.sqlite'));
  }

  List<Map<String, dynamic>> all() => db
      .select('SELECT payload FROM tasks ORDER BY rowid DESC')
      .map(
        (r) => Map<String, dynamic>.from(
          jsonDecode(r['payload'] as String) as Map,
        ),
      )
      .toList();
  int fullReads = 0, payloadCharsRead = 0;
  Map<String, dynamic>? get(String id) {
    fullReads++;
    final rows = db.select('SELECT payload FROM tasks WHERE id=?', [id]);
    if (rows.isNotEmpty)
      payloadCharsRead += (rows.first['payload'] as String).length;
    return rows.isEmpty
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(rows.first['payload'] as String) as Map,
          );
  }

  void put(Map<String, dynamic> row) {
    final id = row['id'] as String;
    final payload = jsonEncode(row);
    final previous = db.select(
      'SELECT rowid AS sequence,payload,parent_id,status,view_json FROM tasks WHERE id=?',
      [id],
    ).firstOrNull;
    if (previous?['payload'] == payload) return;
    final view = taskView(row);
    db.execute(
      'INSERT INTO tasks(id,payload,status,parent_id,round_id,view_json,server,cloud_account) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload,status=excluded.status,parent_id=excluded.parent_id,round_id=excluded.round_id,view_json=excluded.view_json,server=excluded.server,cloud_account=excluded.cloud_account',
      [
        id,
        payload,
        row['status'],
        row['file_parent'] ?? row['archive_parent'],
        row['round_id'],
        jsonEncode(view),
        row['server'],
        row['cloud_account'],
      ],
    );
    _sequences[id] = previous?['sequence'] as int? ?? db.lastInsertRowId;
    if (_viewsLoaded) _views[id] = view;
    revision++;
    changed.add(id);
    final oldView = previous == null
        ? null
        : jsonDecode(previous['view_json'] as String) as Map;
    final structural =
        oldView == null ||
        const [
          'status',
          'file_parent',
          'archive_parent',
          'history_hidden',
          'organization_error',
        ].any((key) => oldView[key] != view[key]);
    if (structural) structureRevision++;
    if (row['status'] == 'file_waiting' && view['has_import_manifest'] == true)
      dirtyParents.add(id);
    for (final parent in [
      previous?['parent_id'],
      row['file_parent'] ?? row['archive_parent'],
    ]) {
      if ((structural ||
              oldView['organization_status'] != view['organization_status']) &&
          parent is String)
        dirtyParents.add(parent);
    }
  }

  Future<Directory> directory(String id) async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/direct_queue/$id')
      ..createSync(recursive: true);
  }

  void delete(String id) {
    final parent = db.select('SELECT parent_id FROM tasks WHERE id=?', [
      id,
    ]).firstOrNull?['parent_id'];
    db.execute('DELETE FROM tasks WHERE id=?', [id]);
    _views.remove(id);
    _sequences.remove(id);
    changed.add(id);
    if (parent is String) dirtyParents.add(parent);
    revision++;
    structureRevision++;
  }

  void transaction(void Function() action) {
    db.execute('BEGIN IMMEDIATE');
    try {
      action();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      _views.clear();
      _sequences.clear();
      _viewsLoaded = false;
      revision++;
      rethrow;
    }
  }

  List<Map<String, dynamic>> cleanupJobs() => db
      .select('SELECT payload FROM cleanup_outbox ORDER BY rowid')
      .map(
        (r) => Map<String, dynamic>.from(
          jsonDecode(r['payload'] as String) as Map,
        ),
      )
      .toList();

  void putCleanup(Map<String, dynamic> job) => db.execute(
    'INSERT INTO cleanup_outbox(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
    [job['id'], jsonEncode(job)],
  );

  void deleteCleanup(String id) =>
      db.execute('DELETE FROM cleanup_outbox WHERE id=?', [id]);

  void close() => db.close();
}
