import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/transfer_progress.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:drift/native.dart';

void main() {
  test('remaining time is phase local and hidden without a usable rate', () {
    expect(transferRemaining(100, 1000, 100), '预计剩余 10 秒');
    expect(transferRemaining(0, 120000, 1000), '预计剩余 2 分钟');
    expect(transferRemaining(0, 7200000, 1000), '预计剩余 2 小时');
    expect(transferRemaining(0, null, 100), '');
    expect(transferRemaining(0, 100, 0), '');
    expect(transferRemaining(0, 100, null), '');
    expect(transferRemaining(100, 100, 10), '');
    expect(transferRemaining(0, 100, double.infinity), '');
  });
  test('byte units and unknown total are consistent', () {
    expect(
      transferByteLabel(256 * 1024 * 1024, 1024 * 1024 * 1024),
      '256 MB / 1 GB',
    );
    expect(transferByteLabel(0, null), '0 B / 大小未知');
    expect(transferSpeedLabel(1536), '1.5 KB/s');
    expect(transferSpeedLabel(null), '计算中');
  });
  test('rolling speed handles stalls, retries and fresh baselines', () {
    var now = DateTime(2026);
    final rate = TransferRate(clock: () => now);
    rate.sample(1000);
    expect(rate.bytesPerSecond, isNull);
    now = now.add(const Duration(seconds: 1));
    rate.sample(2024);
    expect(rate.bytesPerSecond, 1024);
    now = now.add(const Duration(seconds: 3));
    expect(rate.bytesPerSecond, 0);
    rate.sample(1000);
    expect(rate.bytesPerSecond, isNull);
  });
  test(
    'cleaning history keeps offline index and file after reopening',
    () async {
      final dir = await Directory.systemTemp.createTemp('history-preserved');
      final media = File('${dir.path}/video.mp4');
      await media.writeAsBytes([1, 2, 3]);
      final file = File('${dir.path}/offline.sqlite');
      var db = OfflineDatabase(NativeDatabase(file));
      await db.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'v',
          title: 'video',
          localPath: media.path,
        ),
      );
      await expectLater(db.hideDownloadHistory('v'), throwsStateError);
      await db.setDownloadStatus('v', 'completed');
      await db.hideDownloadHistory('v');
      expect(await db.watchHiddenDownloadHistory().first, {'v'});
      await db.close();
      db = OfflineDatabase(NativeDatabase(file));
      expect(await db.watchHiddenDownloadHistory().first, {'v'});
      expect((await db.downloadFor('v'))!.localPath, media.path);
      expect(await media.readAsBytes(), [1, 2, 3]);
      await db.hideDownloadHistory('v', hidden: false);
      expect(await db.watchHiddenDownloadHistory().first, isEmpty);
      await db.close();
      await dir.delete(recursive: true);
    },
  );

  test(
    'live chunk bytes are counted once, completed members retain the denominator',
    () {
      final rows = <Map<String, dynamic>>[
        {'task_key': 'a', 'size': 100, 'done': 100, 'status': 'received'},
        {'task_key': 'b', 'size': 100, 'done': 20, 'status': 'uploading'},
      ];
      final progress = summarizeTransfers(
        rows,
        live: {
          'b': {'done': 50},
        },
      );
      expect(progress['percent'], 75);
      expect(progress['count'], 2);
      expect(progress['pending'], 1);
      expect(
        summarizeTransfers(
          rows,
          live: {
            'b': {'done': 500},
          },
        )['percent'],
        100,
      );
      expect(
        summarizeTransfers(
          rows,
          live: {
            'b': {'done': 10},
          },
        )['percent'],
        55,
        reason: 'a failed chunk attempt must not accumulate bytes',
      );
    },
  );
  test('unknown sizes remain indeterminate and failures are explicit', () {
    final result = summarizeTransfers([
      {'task_key': 'a', 'size': 0, 'done': 0, 'status': 'preparing'},
      {'task_key': 'b', 'size': 100, 'done': 20, 'status': 'failed'},
    ]);
    expect(result['indeterminate'], isTrue);
    expect(result['failed'], 1);
  });
  test(
    'ledger survives reopen and starts a new batch after completion',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'imagefind-ledger',
      );
      final file = File('${directory.path}/transfers.sqlite');
      var db = OfflineDatabase(NativeDatabase(file));
      addTearDown(() async {
        await db.close();
        await directory.delete(recursive: true);
      });
      await db.syncProgressBatch('server', 'upload', [
        {'task_key': 'a', 'size': 100, 'done': 20, 'status': 'uploading'},
        {'task_key': 'b', 'size': 100, 'done': 0, 'status': 'queued'},
      ]);
      await db.close();
      db = OfflineDatabase(NativeDatabase(file));
      await db.finishUploadProgress('a', 100, completed: true);
      expect(
        summarizeTransfers(
          await db.progressBatch('server', 'upload'),
        )['percent'],
        50,
      );
      await db.finishUploadProgress('b', 100, completed: true);
      await db.syncProgressBatch('server', 'upload', [
        {'task_key': 'c', 'size': 200, 'done': 0, 'status': 'queued'},
      ]);
      final rows = await db.progressBatch('server', 'upload');
      expect(rows, hasLength(1));
      expect(rows.single['task_key'], 'c');
      expect(await db.progressBatch('other', 'upload'), isEmpty);
      expect(await db.progressBatch('server', 'download'), isEmpty);
      await db.finishUploadProgress('c', 200, completed: false);
      expect(await db.progressBatch('server', 'upload'), isEmpty);
    },
  );
}
