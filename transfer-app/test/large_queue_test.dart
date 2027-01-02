import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';

class IndexedOnlyStore extends QueueStore {
  IndexedOnlyStore(super.db);
  @override
  List<Map<String, dynamic>> all() => throw StateError('full payload scan');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [1000, 5000, 10000]) {
    test(
      '$count legacy tasks migrate, page and publish bounded deltas',
      () async {
        final db = sqlite3.openInMemory();
        db.execute(
          'CREATE TABLE tasks(id TEXT PRIMARY KEY,payload TEXT NOT NULL)',
        );
        final insert = db.prepare('INSERT INTO tasks VALUES(?,?)');
        db.execute('BEGIN');
        for (var i = 0; i < count; i++) {
          insert.execute([
            't$i',
            jsonEncode({
              'id': 't$i',
              'kind': 'local',
              'status': i % 4 == 0 ? 'paused' : 'completed',
              'name': 'media-$i.mp4',
              'nonce': 'keep-$i',
              'size': 1024,
              'done': 1024,
              'cloud_session': {'parts': List.generate(200, (n) => n)},
              'file_import_entries': List.generate(
                20,
                (n) => {'name': '$n.mp4'},
              ),
            }),
          ]);
        }
        db.execute('COMMIT');
        insert.close();
        final clock = Stopwatch()..start();
        final store = IndexedOnlyStore(db);
        addTearDown(store.close);
        final migrationMs = clock.elapsedMilliseconds;
        final worker = TransferWorker(store);
        final messages = <Map<String, dynamic>>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(workerChannel, (MethodCall call) async {
              messages.add(Map<String, dynamic>.from(call.arguments as Map));
              return null;
            });
        clock.reset();
        final page = worker.queryTasks({});
        final pageMs = clock.elapsedMilliseconds;
        expect(page['items'], hasLength(100));
        expect(page['next'], 100);
        expect(page['total'], count);
        expect(
          (worker.queryTasks({'keysOnly': true})['keys'] as List),
          hasLength(count),
        );
        final view = (page['items'] as List).first as Map;
        expect(view.containsKey('cloud_session'), false);
        expect(view.containsKey('file_import_entries'), false);
        expect(store.get('t0')!['nonce'], 'keep-0');
        await worker.publish();
        store.put({...store.get('t1')!, 'done': 512});
        await worker.publish();
        final messageBytes = utf8.encode(jsonEncode(messages.last)).length;
        expect(messages.last['updates'], hasLength(1));
        expect(messages.last.containsKey('tasks'), false);
        expect(messageBytes, lessThan(12000));
        final revision = store.revision;
        store.put(store.get('t1')!);
        expect(
          store.revision,
          revision,
          reason: 'identical status must not write',
        );
        // Scheduling/cleanup must never decode the full history payload list.
        await worker.tick();
        expect(worker.queryTasks({'filter': 'attention'})['total'], count ~/ 4);
        // Useful local baseline, not a claim about phone frame times.
        final baselineBytes = db
            .select('SELECT SUM(length(payload)) AS n FROM tasks')
            .first['n'];
        // ignore: avoid_print
        print(
          'QUEUE_PERF count=$count migrationMs=$migrationMs pageMs=$pageMs legacyPayloadBytes=$baselineBytes deltaBytes=$messageBytes',
        );
      },
    );
  }

  test(
    'child filtering, rollback and account boundaries survive projections',
    () {
      final store = QueueStore(sqlite3.openInMemory());
      addTearDown(store.close);
      store.put({'id': 'p', 'kind': 'local', 'status': 'completed'});
      store.put({
        'id': 'c',
        'kind': 'local',
        'status': 'failed',
        'file_parent': 'p',
      });
      store.put({
        'id': 'foreign',
        'kind': 'upload',
        'status': 'queued',
        'server': 'https://other',
      });
      final worker = TransferWorker(store);
      expect(worker.queryTasks({'filter': 'attention'})['total'], 1);
      expect(worker.queryTasks({'parent': 'p'})['total'], 1);
      expect(
        worker.queryTasks({'keysOnly': true})['keys'],
        unorderedEquals(['p', 'c']),
      );
      expect(
        () => store.transaction(() {
          store.put({'id': 'c', 'kind': 'local', 'status': 'completed'});
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      expect(store.views.firstWhere((r) => r['id'] == 'c')['status'], 'failed');
    },
  );
}
