import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/download_validation.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/transfer_host.dart';
import 'package:imagefind_mobile/src/upload_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('scheduler waits preserve auth and Wi-Fi restrictions under VPN', () {
    String? reason({
      bool auth = true,
      bool online = true,
      bool wifi = false,
      bool cellular = true,
      bool leased = false,
      String scheduler = 'waiting_system',
    }) => transferBlockingReason(
      authenticated: auth,
      connected: online,
      wifi: wifi,
      cellular: cellular,
      leased: leased,
      schedulerReason: scheduler,
    );
    expect(reason(), 'waiting_system');
    expect(reason(scheduler: 'schedule_failed'), 'schedule_failed');
    expect(reason(scheduler: 'system_interrupted'), 'system_interrupted');
    expect(reason(leased: true, scheduler: 'system_interrupted'), isNull);
    expect(reason(cellular: false, leased: true), 'waiting_wifi');
    expect(reason(online: false, leased: true), 'offline');
    expect(reason(auth: false, leased: true), 'login_required');
    expect(reason(wifi: true, cellular: false, leased: true), isNull);
  });

  test('uploads and downloads share two cancellable permits', () async {
    final pool = TransferPermits();
    final first = await pool.acquire(UploadCancellationToken());
    final second = await pool.acquire(UploadCancellationToken());
    final cancelled = UploadCancellationToken();
    final waiting = pool.acquire(cancelled);
    final failure = expectLater(waiting, throwsA(isA<UploadPaused>()));
    cancelled.cancel();
    await failure;
    var claimed = false;
    final third = pool.acquire(UploadCancellationToken()).then((release) {
      claimed = true;
      return release;
    });
    await Future<void>.delayed(Duration.zero);
    expect(claimed, isFalse);
    expect(pool.active, 2);
    first();
    final release = await third;
    expect(pool.active, 2);
    first(); // releasing twice cannot grant another slot
    expect(pool.active, 2);
    second();
    release();
    expect(pool.active, 0);
  });

  test(
    'playback and thermal budgets drain and resume the shared queue',
    () async {
      final pool = TransferPermits();
      final first = await pool.acquire(UploadCancellationToken());
      final second = await pool.acquire(UploadCancellationToken());
      pool.setLimit(1);
      var started = false;
      final queued = pool.acquire(UploadCancellationToken()).then((release) {
        started = true;
        return release;
      });
      first();
      await Future<void>.delayed(Duration.zero);
      expect(started, isFalse);
      pool.setLimit(0);
      second();
      await Future<void>.delayed(Duration.zero);
      expect(started, isFalse);
      expect(pool.active, 0);
      pool.setLimit(1);
      (await queued)();
      expect(pool.active, 0);
    },
  );

  test('server ownership cannot be overwritten by re-enqueue', () async {
    final db = OfflineDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.bindTransfer(
      'download',
      'v',
      'http://nas-a',
      payload: '{"video":1}',
    );
    await db.bindTransfer('download', 'v', 'http://nas-b', cellular: true);
    var context = (await db.transferContext('download', 'v'))!;
    expect(context['server'], 'http://nas-a');
    expect(context['cellular'], 0);
    await db.updateTransfer(
      'download',
      'v',
      cellular: true,
      interruption: 'waiting_wifi',
      schedulerId: '4817',
    );
    context = (await db.transferContext('download', 'v'))!;
    expect(context['cellular'], 1);
    expect(context['interruption'], 'waiting_wifi');
    expect(context['scheduler_id'], '4817');
  });

  test('v2 migration preserves partial downloads and uploads', () async {
    final root = await Directory.systemTemp.createTemp('transfer-migration-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/queue.sqlite');
    var db = OfflineDatabase(NativeDatabase(file));
    await db.saveDownload(
      OfflineEntriesCompanion.insert(
        videoId: 'v',
        title: 'video',
        localPath: '/old/video.mp4',
      ),
    );
    await db.saveUpload(
      UploadEntriesCompanion.insert(
        key: 'u',
        sourceId: 's',
        filename: 'clip.mp4',
        sizeBytes: 32,
      ),
    );
    await db.customStatement('DROP TABLE transfer_contexts');
    await db.customStatement('PRAGMA user_version = 2');
    await db.close();
    db = OfflineDatabase(NativeDatabase(file));
    expect((await db.downloadFor('v'))!.localPath, '/old/video.mp4');
    expect((await db.uploadFor('u'))!.sizeBytes, 32);
    await db.bindTransfer('upload', 'u', 'http://nas');
    expect((await db.transferContext('upload', 'u'))!['server'], 'http://nas');
    await db.close();
  });

  test(
    'resume requires identity; same-length changed source restarts',
    () async {
      final root = await Directory.systemTemp.createTemp('download-version-');
      addTearDown(() => root.delete(recursive: true));
      final path = '${root.path}/v.part';
      expect(await checkpointDownloadSource(path, {'length': 16}), isFalse);
      expect(await checkpointDownloadSource(path, {'length': 16}), isFalse);
      expect(
        await checkpointDownloadSource(path, {'length': 16, 'etag': 'a'}),
        isFalse,
      );
      expect(
        await checkpointDownloadSource(path, {'length': 16, 'etag': 'a'}),
        isTrue,
      );
      expect(
        await checkpointDownloadSource(path, {'length': 16, 'etag': 'b'}),
        isFalse,
      );
      expect(
        await checkpointDownloadSource(path, {'length': 32, 'etag': 'b'}),
        isFalse,
      );
    },
  );
}
