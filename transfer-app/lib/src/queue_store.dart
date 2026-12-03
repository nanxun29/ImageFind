import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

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
  }
  final Database db;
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
  Map<String, dynamic>? get(String id) {
    final rows = db.select('SELECT payload FROM tasks WHERE id=?', [id]);
    return rows.isEmpty
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(rows.first['payload'] as String) as Map,
          );
  }

  void put(Map<String, dynamic> row) => db.execute(
    'INSERT INTO tasks(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
    [row['id'], jsonEncode(row)],
  );
  Future<Directory> directory(String id) async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/direct_queue/$id')
      ..createSync(recursive: true);
  }

  void delete(String id) => db.execute('DELETE FROM tasks WHERE id=?', [id]);

  void transaction(void Function() action) {
    db.execute('BEGIN IMMEDIATE');
    try {
      action();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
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
