import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';

void main() {
  for (final count in [1000, 5000, 10000]) {
    test('$count tasks use joined metadata and omit checkpoint payloads', () async {
      final db = OfflineDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.transaction(() async {
        await db.batch((batch) {
          batch.insertAll(db.uploadEntries, [
            for (var i = 0; i < count; i++)
              UploadEntriesCompanion.insert(
                key: 'u$i',
                sourceId: 's',
                filename: '$i.mp4',
                sizeBytes: 1000,
                status: Value(i == 0 ? 'queued' : 'paused'),
                receivedJson: Value('[${List.filled(200, '1').join(',')}]'),
              ),
          ]);
          batch.insertAll(db.offlineEntries, [
            for (var i = 0; i < count; i++)
              OfflineEntriesCompanion.insert(
                videoId: 'd$i',
                title: '$i',
                localPath: '',
                status: const Value('completed'),
              ),
          ]);
        });
        await db.customStatement(
          "INSERT INTO transfer_contexts(kind,task_key,server) SELECT 'upload',key,'https://nas' FROM upload_entries",
        );
        await db.customStatement(
          "INSERT INTO transfer_contexts(kind,task_key,server) SELECT 'download',video_id,'https://nas' FROM offline_entries",
        );
      });
      final clock = Stopwatch()..start();
      final rows = await db.transferQueueMetadata();
      final joinMs = clock.elapsedMilliseconds;
      expect(rows, hasLength(count * 2));
      expect(
        rows.every(
          (r) => !r.containsKey('received_json') && !r.containsKey('payload'),
        ),
        true,
      );
      expect(await db.uploadQueue(pendingOnly: true), hasLength(1));
      final views = await db.uploadQueue(lightweight: true);
      expect(views.first.receivedJson, '[]');
      expect((await db.uploadFor('u0'))!.receivedJson.length, greaterThan(200));
      expect(await db.ownedDownloads('https://nas'), hasLength(count));
      expect(await db.ownedDownloads('https://other'), isEmpty);
      final page = await db.taskPage('https://nas');
      expect(page['items'], hasLength(100));
      expect(page['total'], count);
      expect(page['next'], 100);
      expect(
        (page['items'] as List).every((r) => r['receivedJson'] == '[]'),
        true,
      );
      expect((await db.taskPage('https://other'))['items'], isEmpty);
      expect(
        (await db.taskPage('https://nas', filter: 'active'))['total'],
        count,
      );
      await db.applyTransferStatuses([('upload', 'u0', 'offline', 'waiting')]);
      expect((await db.uploadFor('u0'))!.status, 'offline');
      expect((await db.uploadFor('u0'))!.receivedJson.length, greaterThan(200));
      // ignore: avoid_print
      print('QUEUE_PERF count=$count joinedRows=${rows.length} joinMs=$joinMs');
    });
  }
}
