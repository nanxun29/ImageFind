import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';

void main() {
  test('superseded scope switch rolls back its active projection', () async {
    final database = OfflineDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.saveDownload(
      OfflineEntriesCompanion.insert(
        videoId: 'old',
        title: '旧视频',
        localPath: '/old.mp4',
      ),
    );
    var checks = 0;
    await expectLater(
      database.switchDownloadScope(
        'old',
        'new',
        stillCurrent: () => ++checks == 1,
      ),
      throwsStateError,
    );
    expect(await database.downloadFor('old'), isNotNull);
  });
  test(
    'same-server alias preserves locally owned upload history and progress',
    () async {
      final database = OfflineDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.bindTransfer('upload', 'local-task', 'https://old.test');
      await database.linkUploadHistory('remote-upload', 'local-task');
      await database.cacheClientUpload('https://old.test', {
        'id': 'remote-upload',
        'status': 'completed',
      });
      await database.customStatement(
        "INSERT INTO transfer_progress(server,kind,task_key,size,done,status) VALUES(?,?,?,?,?,?)",
        ['https://old.test', 'upload', 'local-task', 100, 50, 'uploading'],
      );
      await database.moveServerEndpoint(
        'https://old.test',
        'https://alias.test',
      );
      expect(await database.localUploadIds('https://old.test'), isEmpty);
      expect(await database.localUploadIds('https://alias.test'), [
        'remote-upload',
      ]);
      expect(
        (await database.cachedClientUploads('https://alias.test')).single['id'],
        'remote-upload',
      );
      expect(
        (await database.progressBatch(
          'https://alias.test',
          'upload',
        )).single['done'],
        50,
      );
      expect(
        (await database.transferContext('upload', 'local-task'))!['server'],
        'https://alias.test',
      );
    },
  );
  test(
    'same video IDs, paths, task ownership and hidden history remain isolated',
    () async {
      final database = OfflineDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'same',
          title: '旧视频',
          localPath: '/old/movie.mkv',
          status: const Value('completed'),
        ),
      );
      await database.bindTransfer('download', 'same', 'https://old.test');
      await database.hideDownloadHistory('same');
      await database.switchDownloadScope(
        'old',
        'new',
        endpoint: 'https://new.test',
      );
      expect(await database.downloadFor('same'), isNull);
      expect(await database.watchHiddenDownloadHistory().first, isEmpty);
      await database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'same',
          title: '新视频',
          localPath: '/new/movie.mp4',
          status: const Value('completed'),
        ),
      );
      await database.bindTransfer('download', 'same', 'https://new.test');
      await database.switchDownloadScope(
        'new',
        'old',
        endpoint: 'https://old-alias.test',
      );
      expect((await database.downloadFor('same'))!.localPath, '/old/movie.mkv');
      expect(
        (await database.transferContext('download', 'same'))!['server'],
        'https://old-alias.test',
      );
      expect(
        await database.watchHiddenDownloadHistory().first,
        contains('same'),
      );
      await database.removeDownload('same');
      await database.switchDownloadScope('old', 'new');
      expect((await database.downloadFor('same'))!.localPath, '/new/movie.mp4');
      await database.switchDownloadScope('new', 'old');
      expect(
        await database.downloadFor('same'),
        isNull,
        reason: 'a deleted legacy row must not return from an older snapshot',
      );
    },
  );
}
