import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/catalog_memory.dart';

void main() {
  test(
    'five minute freshness, background update and request coalescing',
    () async {
      var now = DateTime(2026);
      final cache = CatalogMemory(now: () => now);
      var calls = 0;
      Future<List<int>> load() async => [++calls];
      expect(await cache.read('videos', load), [1]);
      expect(await cache.read('videos', load), [1]);
      expect(calls, 1);
      now = now.add(const Duration(minutes: 5));
      final pending = Completer<List<int>>();
      expect(
        await cache.read('videos', () {
          calls++;
          return pending.future;
        }),
        [1],
      );
      expect(
        await cache.read('videos', () {
          calls++;
          return pending.future;
        }),
        [1],
      );
      expect(calls, 2);
      pending.complete([2]);
      await Future<void>.delayed(Duration.zero);
      expect(cache.peek<List<int>>('videos'), [2]);
    },
  );
  test(
    'failed refresh preserves previous data and waits for explicit retry',
    () async {
      final cache = CatalogMemory();
      cache.store('videos', [1]);
      cache.invalidate();
      var calls = 0;
      Future<List<int>> fail() async {
        calls++;
        throw StateError('offline');
      }

      expect(await cache.read('videos', fail), [1]);
      await Future<void>.delayed(Duration.zero);
      expect(cache.error('videos'), isNotNull);
      expect(await cache.read('videos', fail), [1]);
      expect(calls, 1);
      await expectLater(
        cache.read('videos', fail, force: true),
        throwsStateError,
      );
      expect(cache.peek<List<int>>('videos'), [1]);
      expect(await cache.read('videos', () async => [2], force: true), [2]);
      expect(cache.error('videos'), isNull);
    },
  );
  test('simultaneous first reads issue one request', () async {
    final cache = CatalogMemory();
    var calls = 0;
    final pending = Completer<int>();
    Future<int> load() {
      calls++;
      return pending.future;
    }

    final a = cache.read('a', load), b = cache.read('a', load);
    pending.complete(42);
    expect(await a, 42);
    expect(await b, 42);
    expect(calls, 1);
  });
  test('old session responses cannot populate new session cache', () async {
    final cache = CatalogMemory();
    final pending = Completer<int>();
    final old = cache.read('a', () => pending.future);
    cache.clear();
    expect(await cache.read('a', () async => 2), 2);
    pending.complete(1);
    await old;
    expect(cache.peek<int>('a'), 2);
  });
  test(
    'invalidation during request does not mark old response fresh',
    () async {
      final cache = CatalogMemory();
      final pending = Completer<int>();
      final request = cache.read('a', () => pending.future);
      cache.invalidate();
      pending.complete(1);
      await request;
      expect(cache.stale('a'), isTrue);
      expect(await cache.read('a', () async => 2, force: true), 2);
      expect(cache.stale('a'), isFalse);
    },
  );
  test('LRU enforces query and record bounds and prefers visible entries', () {
    final cache = CatalogMemory(maxQueries: 2, maxRecords: 5);
    cache.store('a', [1, 2], count: 2);
    cache.pin('a');
    cache.store('b', [3, 4], count: 2);
    cache.store('c', [5, 6], count: 2);
    expect(cache.peek<Object>('b'), isNull);
    expect(cache.peek<Object>('a'), isNotNull);
    expect(cache.queryCount, 2);
    cache.store('d', List.generate(6, (i) => i), count: 6);
    expect(cache.recordCount, lessThanOrEqualTo(5));
    expect(cache.queryCount, lessThanOrEqualTo(2));
  });
  test('saving scroll position does not extend cache freshness', () {
    var now = DateTime(2026);
    final cache = CatalogMemory(now: () => now);
    cache.store('a', 1);
    now = now.add(const Duration(minutes: 6));
    cache.store('a', 2, touch: false);
    expect(cache.stale('a'), isTrue);
  });
  testWidgets(
    'event progress never refreshes catalogs and completion bursts coalesce',
    (tester) async {
      var calls = 0;
      final refresh = CatalogEventRefresh(() => calls++);
      refresh.add({'topic': 'connected'});
      for (var i = 0; i < 100; i++) {
        refresh.add({'topic': 'jobs', 'action': 'progress'});
      }
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 0);
      for (var i = 0; i < 100; i++) {
        refresh.add({'topic': 'jobs', 'action': 'finished'});
      }
      refresh.add({'topic': 'videos'});
      await tester.pump(const Duration(milliseconds: 999));
      expect(calls, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls, 1);
      refresh.add({'topic': 'people'});
      refresh.dispose();
      await tester.pump(const Duration(seconds: 2));
      expect(calls, 1);
    },
  );
  test(
    'video edits and deletion update cached JSON lists without losing their type',
    () async {
      final memory = CatalogMemory();
      memory.store('videos?{}', <Map<String, dynamic>>[
        {'id': 'a', 'title': 'old'},
        {'id': 'b', 'title': 'keep'},
      ], count: 2);
      memory.updateVideo('a', {'id': 'a', 'title': 'new'}, Object());
      expect(
        memory.peek<List<Map<String, dynamic>>>('videos?{}')!.first['title'],
        'new',
      );
      memory.removeVideo('a');
      final rows = await memory.read(
        'videos?{}',
        () async => <Map<String, dynamic>>[
          {'id': 'b', 'title': 'keep'},
        ],
      );
      expect(rows.map((row) => row['id']), ['b']);
    },
  );
  test(
    'oversized responses remain usable without caching or update loops',
    () async {
      final memory = CatalogMemory(maxRecords: 2);
      final notifications = <String>[];
      final subscription = memory.changes.listen(notifications.add);
      expect(
        await memory.read(
          'a',
          () async => [1, 2, 3],
          count: (rows) => rows.length,
        ),
        [1, 2, 3],
      );
      await Future<void>.delayed(Duration.zero);
      expect(memory.recordCount, 0);
      expect(notifications, isEmpty);
      await subscription.cancel();
    },
  );
}
