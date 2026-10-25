import 'dart:io';
import 'dart:typed_data';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/offline_catalog.dart';

void main() {
  late OfflineDatabase db;
  late Directory root;
  late OfflineCatalog catalog;
  setUp(() async {
    db = OfflineDatabase(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('offline-catalog-');
    catalog = OfflineCatalog(db, rootOverride: root);
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });
  Map<String, dynamic> video(String id) => {
    'id': id,
    'title': '视频 $id',
    'duration_ms': 60000,
    'last_played_at': 'server-1',
    'description': '已识别摘要',
    'favorited': 1,
    'thumbnail_url': '/api/v1/frames/f/thumbnail',
  };
  test(
    'metadata and images survive reopen and exclude credentials and signed URLs',
    () async {
      final scope = catalog.namespace('http://server-a');
      await catalog.save(scope, {
        'items': [
          {
            ...video('a'),
            'config': {'password': 'secret'},
            'playback_url': 'https://private?token=secret',
          },
        ],
      }, thumbnail: (_) async => Uint8List.fromList([1, 2, 3]));
      await catalog.settled;
      final reopened = OfflineCatalog(db, rootOverride: root),
          row = await reopened.record(scope, 'a');
      expect(row!['description'], '已识别摘要');
      expect(row['favorited'], 1);
      expect(row.containsKey('config'), isFalse);
      expect(row.containsKey('playback_url'), isFalse);
      expect(
        await reopened.image(scope, '/api/v1/frames/f/thumbnail'),
        isNotNull,
      );
      await catalog.save(scope, {
        'id': 'a',
        'title': '新标题',
        'duration_ms': 60000,
      });
      expect((await catalog.record(scope, 'a'))!['description'], '已识别摘要');
      await catalog.save(scope, {
        ...video('b'),
        'thumbnail_url': '/api/v1/frames/f/thumbnail?token=secret',
      });
      expect(
        (await catalog.record(scope, 'b'))!.containsKey('thumbnail_url'),
        isFalse,
      );
    },
  );
  test(
    'servers isolate metadata and clearing one keeps other data and downloads',
    () async {
      final a = catalog.namespace('http://a'),
          b = catalog.namespace('http://b');
      await catalog.save(a, video('same'));
      await catalog.save(b, video('same'));
      await catalog.clear(a);
      expect(await catalog.records(a), isEmpty);
      expect(await catalog.records(b), hasLength(1));
      expect(await db.watchDownloads().first, isEmpty);
    },
  );
  test(
    'progress queue replaces stale pending event and acknowledgement preserves a newer event',
    () async {
      const scope = 'test';
      await catalog.save(scope, video('v'));
      await catalog.queueProgress(scope, 'v', 12000, false);
      final first = (await catalog.pending(scope)).single;
      expect(first['baseline'], 'server-1');
      await catalog.queueProgress(scope, 'v', 23000, false);
      await catalog.acknowledge(scope, first, {
        'last_played_at': 'server-2',
        'progress_ms': 12000,
      });
      final newer = (await catalog.pending(scope)).single;
      expect(newer['position_ms'], 23000);
      expect(newer['baseline'], 'server-2');
      expect(newer['event_id'], isNot(first['event_id']));
      await catalog.acknowledge(scope, newer, {
        'last_played_at': 'server-3',
        'progress_ms': 23000,
      });
      expect(await catalog.pending(scope), isEmpty);
      expect((await catalog.record(scope, 'v'))!['progress_ms'], 23000);
    },
  );
  test('discarding an old event cannot erase a newer pending watch', () async {
    const scope = 'test';
    await catalog.queueProgress(scope, 'v', 1000, false);
    final old = (await catalog.pending(scope)).single;
    await catalog.queueProgress(scope, 'v', 5000, true);
    await catalog.discard(scope, old);
    final current = (await catalog.pending(scope)).single;
    expect(current['position_ms'], 5000);
    expect(current['completed'], 1);
  });
}
