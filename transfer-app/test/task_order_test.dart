import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/task_order.dart';

void main() {
  test(
    'uploads lead active work and equal priority remains stable without mutating queue',
    () {
      final rows = <Map<String, dynamic>>[
        {'id': 'done', 'status': 'completed'},
        {'id': 'queued-1', 'status': 'queued'},
        {'id': 'down', 'status': 'downloading'},
        {'id': 'up-1', 'status': 'uploading'},
        {'id': 'queued-2', 'status': 'waiting_wifi'},
        {'id': 'up-2', 'status': 'uploading'},
        {'id': 'failed', 'status': 'failed'},
        {'id': 'copy', 'status': 'copying'},
      ];
      expect(orderedTasks(rows).map((r) => r['id']).toList(), [
        'up-1',
        'up-2',
        'down',
        'copy',
        'queued-1',
        'queued-2',
        'failed',
        'done',
      ]);
      expect(rows.first['id'], 'done');
    },
  );
}
