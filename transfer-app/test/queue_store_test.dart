import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/queue_store.dart';

void main() {
  test(
    'durable task keeps nonce, part checkpoints and user pause after reopen',
    () async {
      final temp = await Directory.systemTemp.createTemp('transfer-queue-');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/queue.db';
      var store = QueueStore(sqlite3.open(path));
      final task = {
        'id': 'task',
        'status': 'paused',
        'nonce': 'persisted-nonce',
        'cloud_session': {
          'fileId': 'file',
          'parts': [1, 3],
        },
        'promoted': true,
      };
      store.put(task);
      store.close();
      store = QueueStore(sqlite3.open(path));
      expect(store.get('task'), task);
      expect(store.all(), [task]);
      store.close();
    },
  );
}
