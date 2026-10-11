import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';

void main() {
  late OfflineDatabase database;

  setUp(() => database = OfflineDatabase(NativeDatabase.memory()));
  tearDown(() => database.close());

  test('the upload queue table ships with schema version 3', () async {
    expect(database.schemaVersion, 3);

    await database.saveUpload(
      UploadEntriesCompanion.insert(
        key: 'k1',
        sourceId: 's1',
        filename: 'movie.mp4',
        sizeBytes: 2048,
      ),
    );

    final row = await database.uploadFor('k1');
    expect(row?.status, 'queued');
    expect(row?.conflict, 'rename');
    expect(row?.receivedJson, '[]');
    expect(await database.resumableUploads(), hasLength(1));

    await database.saveUpload(
      UploadEntriesCompanion.insert(
        key: 'k2',
        sourceId: 's1',
        filename: 'done.mp4',
        sizeBytes: 1,
        status: const Value('handed_off'),
      ),
    );
    expect(
      (await database.resumableUploads()).map((row) => row.key),
      ['k1'],
      reason: 'handed-off rows belong to the server',
    );
  });

  test(
    'offline progress survives an upsert and can become completed',
    () async {
      await database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'v1',
          title: '测试视频',
          localPath: 'video.mp4',
          partialPath: const Value('video.mp4.part'),
          bytesDownloaded: const Value(512),
          totalBytes: const Value(1024),
          status: const Value('downloading'),
        ),
      );
      await database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'v1',
          title: '测试视频',
          localPath: 'video.mp4',
          partialPath: const Value(null),
          bytesDownloaded: const Value(1024),
          totalBytes: const Value(1024),
          status: const Value('completed'),
        ),
      );

      final entry = await database.downloadFor('v1');
      expect(entry?.status, 'completed');
      expect(entry?.partialPath, null);
      expect(entry?.bytesDownloaded, 1024);
    },
  );
}
