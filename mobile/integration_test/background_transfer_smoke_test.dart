import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:imagefind_mobile/main.dart' as app;
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/transfer_host.dart';
import 'package:imagefind_mobile/src/transfer_services.dart';
import 'package:imagefind_mobile/src/upload_engine.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const root = String.fromEnvironment('SMOKE_SERVER');
  const cellular = bool.fromEnvironment('SMOKE_CELLULAR');
  testWidgets(
    'native host transfers after leaving UI and verifies bytes',
    (tester) async {
      // Preserve the separate-library background entrypoint in this test bundle.
      expect(app.backgroundTransferMain, isA<Function>());
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: Text('Android 后台传输验证'))),
        ),
      );
      await tester.runAsync(() async {
        const storage = FlutterSecureStorage();
        await storage.write(key: 'imagefind.server', value: root);
        await storage.write(
          key: 'imagefind.session.cookie',
          value: 'debug-session',
        );
        await storage.write(key: 'imagefind.session.csrf', value: 'debug-csrf');
        final api = ImageFindApi(storage)..debugConfigure(root);
        final database = OfflineDatabase();
        final host = AndroidTransferHost.instance;
        await host.bind(api);
        await host.setDefaultCellular(cellular);
        final download = OfflineDownloadController(api, database, remote: host);
        final upload = DeviceUploadController(api, database, remote: host);
        await host.command('pauseAll');
        for (final previous in await database.uploadQueue()) {
          await host.command('cancel', kind: 'upload', key: previous.key);
        }
        if (await database.downloadFor('bg-smoke') != null)
          await download.remove('bg-smoke');
        final directory = await getApplicationSupportDirectory();
        final source = File(
          '${directory.path}/background-upload-${DateTime.now().microsecondsSinceEpoch}.mp4',
        );
        final block = Uint8List.fromList(
          List.generate(128 * 1024, (i) => i % 256),
        );
        final writer = source.openWrite();
        for (var index = 0; index < 256; index++) {
          writer.add(block);
        }
        await writer.flush();
        await writer.close();
        final expected = (await sha256.bind(source.openRead()).first)
            .toString();
        await upload.enqueueCandidates([
          UploadCandidate(
            filename: 'background-upload-smoke.mp4',
            declaredSize: await source.length(),
            sourcePath: source.path,
          ),
        ], sourceId: 'smoke-source');
        // Exercise a persisted legacy interruption after at least one chunk.
        final chunkDeadline = DateTime.now().add(const Duration(seconds: 90));
        UploadEntry? checkpoint;
        while (DateTime.now().isBefore(chunkDeadline)) {
          final rows = await database.uploadQueue();
          if (rows.isNotEmpty && rows.first.bytesSent > 0) {
            checkpoint = rows.first;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        expect(
          checkpoint,
          isNotNull,
          reason: 'Upload never received a system execution lease',
        );
        await host.command('pause', kind: 'upload', key: checkpoint!.key);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final paused = (await database.uploadFor(checkpoint.key))!;
        expect(paused.status, 'paused');
        expect(paused.bytesSent, greaterThan(0));
        await database.customStatement(
          "UPDATE upload_entries SET status = 'system_interrupted' WHERE key = ?",
          [checkpoint.key],
        );
        await host.command('refresh');
        await Future.wait([host.schedule(), host.schedule(), host.schedule()]);
        final resumed = await database.uploadFor(checkpoint.key);
        if (resumed != null) {
          expect(resumed.uploadId, paused.uploadId);
          expect(resumed.bytesSent, greaterThanOrEqualTo(paused.bytesSent));
        }
        debugPrint('LEGACY_INTERRUPTION_RESUMED');
        const video = VideoRecord(
          id: 'bg-smoke',
          title: 'Background smoke.mp4',
          durationMs: 1000,
          downloadUrl: '/api/v1/videos/bg-smoke/download',
        );
        await download.download(video, proxy: true);
        debugPrint('BACKGROUND_READY');
        final deadline = DateTime.now().add(const Duration(minutes: 5));
        while (DateTime.now().isBefore(deadline)) {
          final row = await database.downloadFor(video.id);
          final remaining = await database.uploadQueue();
          if (row?.status == 'completed' && remaining.isEmpty) break;
          if (row?.status == 'failed') fail(row!.error ?? 'download failed');
          if (remaining.any((r) => r.status == 'failed'))
            fail(remaining.first.error ?? 'upload failed');
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        final result = (await database.downloadFor(video.id))!;
        expect(result.status, 'completed');
        final actual =
            (await sha256.bind(File(result.localPath).openRead()).first)
                .toString();
        expect(actual, expected);
        expect(await database.uploadQueue(), isEmpty);
        final scheduler = host.snapshot['scheduler'] as Map;
        expect(
          (scheduler[cellular ? 'cellular' : 'wifi'] as Map)['startedAt'],
          greaterThan(0),
        );
        final context = await database.transferContext('download', video.id);
        expect(context?['server'], api.serverRoot);
        expect(context?['cellular'], cellular ? 1 : 0);
        expect(context?['scheduler_id'], startsWith('uidt:'));
        await host.setDefaultCellular(false);
        await download.remove(video.id);
        upload.dispose();
        download.dispose();
        if (await source.exists()) await source.delete();
        await database.close();
      });
    },
    skip: root.isEmpty,
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
