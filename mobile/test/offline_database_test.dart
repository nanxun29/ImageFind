import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';

void main() {
  late OfflineDatabase database;

  setUp(() => database = OfflineDatabase(NativeDatabase.memory()));
  tearDown(() => database.close());

  test('the upload queue table ships with schema version 7', () async {
    expect(database.schemaVersion, 7);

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

  test('schema 3 migrates without losing queued uploads', () async {
    final directory = await Directory.systemTemp.createTemp(
      'imagefind-migration',
    );
    final file = File('${directory.path}/old.sqlite');
    var old = OfflineDatabase(NativeDatabase(file));
    try {
      await old.saveUpload(
        UploadEntriesCompanion.insert(
          key: 'old',
          sourceId: 'source',
          filename: 'original.mp4',
          sizeBytes: 100,
          localPath: const Value('/original.mp4'),
          receivedJson: const Value('[0,1]'),
        ),
      );
      await old.customStatement('DROP TABLE transfer_progress');
      await old.customStatement('PRAGMA user_version=3');
      await old.close();
      old = OfflineDatabase(NativeDatabase(file));
      expect((await old.uploadFor('old'))?.receivedJson, '[0,1]');
      expect((await old.uploadFor('old'))?.localPath, '/original.mp4');
      expect(await old.progressBatch('server', 'upload'), isEmpty);
    } finally {
      await old.close();
      await directory.delete(recursive: true);
    }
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
