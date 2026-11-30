import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/direct_media.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/transfer_services.dart';
import 'package:imagefind_mobile/src/upload_api.dart';
import 'upload_test_support.dart';

class DownloadApi extends ImageFindApi {
  DownloadApi() : super(const FlutterSecureStorage());
  bool finish = false, failDirect = false, integrityFailure = false;
  final routes = <bool>[];
  final offsets = <int>[];
  Completer<void> wrote = Completer<void>();
  @override
  Future<void> downloadVideoToFile({
    required VideoRecord video,
    required String partialPath,
    required int offset,
    bool proxy = false,
    DirectAccessManifest? directAccess,
    void Function(int, int?)? onProgress,
    UploadCancellationToken? cancelled,
    void Function(int)? onPayloadBytes,
  }) async {
    routes.add(proxy);
    if (!proxy && failDirect) {
      await File(partialPath).writeAsBytes([99, 98, 97]);
      onProgress?.call(3, 8);
      if (integrityFailure)
        throw const DirectDownloadException('下载内容校验失败', fallbackAllowed: false);
      throw const DirectDownloadException('云盘连接超时', fallbackAllowed: true);
    }
    offsets.add(offset);
    final file = File(partialPath);
    await file.writeAsBytes([1, 2, 3, 4], mode: FileMode.append);
    for (var i = 0; i < 2000; i++) {
      onProgress?.call(offset + 4, 8);
    }
    if (!wrote.isCompleted) wrote.complete();
    if (finish) return;
    await cancelled!.whenCancelled;
    throw const UploadPaused();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory sandbox;
  late OfflineDatabase db;
  late DownloadApi api;
  late OfflineDownloadController controller;
  const video = VideoRecord(id: 'clip-1', title: '视频.mp4', durationMs: 1000);
  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('imagefind-download-test-');
    useSupportDirectory(sandbox);
    db = OfflineDatabase(NativeDatabase.memory());
    api = DownloadApi();
    controller = OfflineDownloadController(api, db);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
    await sandbox.delete(recursive: true);
  });

  test(
    'direct failure automatically restarts proxy and persists actual route',
    () async {
      api
        ..finish = true
        ..failDirect = true;
      await controller.download(video);
      expect(api.routes, [false, true]);
      expect(api.offsets, [0]);
      final entry = (await db.downloadFor(video.id))!;
      expect(await File(entry.localPath).readAsBytes(), [1, 2, 3, 4]);
      final context = await db.transferContext('download', video.id);
      final payload = jsonDecode(context!['payload'] as String) as Map;
      expect(payload['actual_transport'], 'proxy');
      expect(payload['fallback_reason'], '云盘连接超时');
    },
  );
  test('integrity failure never silently changes transport', () async {
    api
      ..finish = true
      ..failDirect = true
      ..integrityFailure = true;
    await expectLater(
      controller.download(video),
      throwsA(isA<DirectDownloadException>()),
    );
    expect(api.routes, [false]);
    expect((await db.downloadFor(video.id))!.status, 'failed');
  });
  test(
    'pause interrupts IO, preserves partial bytes and resumes at actual offset',
    () async {
      var updates = 0;
      final subscription = db.watchDownloads().listen((_) => updates++);
      final work = controller.download(video);
      final stopped = expectLater(work, throwsA(isA<UploadPaused>()));
      await api.wrote.future;
      await controller.pause(video.id);
      await stopped;
      var entry = (await db.downloadFor(video.id))!;
      expect(entry.status, 'paused');
      expect(await File(entry.partialPath!).length(), 4);
      expect(
        updates,
        lessThan(15),
        reason: '2000 progress events must not create 2000 database writes',
      );
      api.finish = true;
      await controller.download(video);
      entry = (await db.downloadFor(video.id))!;
      expect(api.offsets, [0, 4]);
      expect(entry.status, 'completed');
      expect(
        updates,
        lessThan(20),
        reason:
            'Repeated final-progress events must not enqueue thousands of database writes',
      );
      expect(await File(entry.localPath).readAsBytes(), [
        1,
        2,
        3,
        4,
        1,
        2,
        3,
        4,
      ]);
      await subscription.cancel();
    },
  );
  test(
    'cancel releases the writer before cleaning partial data, delete removes record',
    () async {
      final stopped = expectLater(
        controller.download(video),
        throwsA(isA<UploadPaused>()),
      );
      await api.wrote.future;
      await controller.cancel(video.id);
      await stopped;
      final entry = (await db.downloadFor(video.id))!;
      expect(entry.status, 'cancelled');
      expect(await File(entry.partialPath!).exists(), isFalse);
      await controller.remove(video.id);
      expect(await db.downloadFor(video.id), isNull);
    },
  );
  test(
    'interrupted download is presented as resumable after restart',
    () async {
      final stopped = expectLater(
        controller.download(video),
        throwsA(isA<UploadPaused>()),
      );
      await api.wrote.future;
      await controller.pause(video.id);
      await stopped;
      await db.setDownloadStatus(video.id, 'downloading');
      await controller.reconcileMissingFiles();
      expect((await db.downloadFor(video.id))!.status, 'paused');
    },
  );
}
