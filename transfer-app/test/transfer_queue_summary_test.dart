import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/transfer_summary.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class HeldWorker extends TransferWorker {
  HeldWorker(super.store);
  final holds = <String, Completer<void>>{};
  @override
  String? blocked(Map<String, dynamic> row) => null;
  @override
  bool owned(Map<String, dynamic> row) => true;
  @override
  Future<void> run(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    final hold = Completer<void>();
    holds['${row['id']}'] = hold;
    await hold.future;
    await finishRun('${row['id']}', token);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(workerChannel, (_) async => null);
  });
  test(
    'all leaves counted once including not started files; commit pending never 100',
    () {
      final rows = <Map<String, dynamic>>[
        {
          'id': 'parent',
          'kind': 'file',
          'size': 100,
          'done': 50,
          'status': 'file_waiting',
        },
        {
          'id': 'a',
          'file_parent': 'parent',
          'kind': 'upload',
          'size': 20,
          'done': 20,
          'status': 'registered',
        },
        {
          'id': 'b',
          'file_parent': 'parent',
          'kind': 'upload',
          'size': 80,
          'done': 0,
          'status': 'queued',
        },
      ];
      final result = summarizeTransfers(rows);
      expect(result['count'], 2);
      expect(result['totalBytes'], 100);
      expect(result['doneBytes'], 20);
      rows[2]['done'] = 80;
      rows[2]['status'] = 'registering';
      expect(summarizeTransfers(rows)['percent'], 99);
      rows[2]['status'] = 'registered';
      expect(summarizeTransfers(rows)['percent'], 100);
    },
  );
  test('unknown sizes and failures have truthful summaries', () {
    final result = summarizeTransfers([
      {'id': 'a', 'kind': 'upload', 'size': 0, 'status': 'queued'},
      {
        'id': 'b',
        'kind': 'download',
        'size': 30,
        'done': 40,
        'status': 'failed',
        'speed': 999,
      },
      {
        'id': 'c',
        'kind': 'upload',
        'size': 20,
        'done': 20,
        'status': 'cancelled',
      },
    ]);
    expect(result['count'], 2);
    expect(result['indeterminate'], true);
    expect(result['doneBytes'], 30);
    expect(result['failed'], 1);
    expect(result['bytesPerSecond'], 0);
  });
  for (final limit in [1, 2, 6]) {
    test(
      'file permits $limit shared by upload and download; parent does not occupy permit',
      () async {
        final store = QueueStore(sqlite3.openInMemory());
        final worker = HeldWorker(store)..parallelFiles = limit;
        store.put({
          'id': 'parent',
          'kind': 'file',
          'file_target': {},
          'status': 'queued',
        });
        for (var n = 0; n < 8; n++) {
          store.put({
            'id': '$n',
            'kind': n.isEven ? 'upload' : 'download',
            'status': 'queued',
          });
        }
        await worker.tick();
        expect(worker.running.length, limit + 1);
        expect(worker.running.containsKey('parent'), true);
        worker.parallelFiles = 1;
        await worker.tick();
        expect(worker.running.length, limit + 1);
        worker.closed = true;
        for (final h in worker.holds.values) {
          h.complete();
        }
        await Future<void>.delayed(Duration.zero);
        store.close();
      },
    );
  }
  test('parallel setting persists and rounds survive restart', () async {
    final store = QueueStore(sqlite3.openInMemory());
    final worker = HeldWorker(store)..closed = true;
    await worker.handle('command', {'action': 'setParallelFiles', 'value': 6});
    expect(store.setting('parallel_files'), '6');
    final round = worker.roundForNewTasks();
    store.put({
      'id': 'a',
      'kind': 'upload',
      'status': 'paused',
      'round_id': round,
    });
    final restored = HeldWorker(store)..closed = true;
    expect(restored.roundForNewTasks(), round);
    store.put({
      'id': 'a',
      'kind': 'upload',
      'status': 'registered',
      'round_id': round,
    });
    expect(restored.roundForNewTasks(), isNot(round));
    store.close();
  });
}
