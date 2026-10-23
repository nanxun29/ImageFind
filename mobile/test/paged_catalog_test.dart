import 'package:imagefind_mobile/src/scroll_to_top.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/catalog_memory.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/paged_catalog.dart';

void main() {
  testWidgets(
    'changed head after returning does not block pagination and tab reselect preserves rows',
    (tester) async {
      var now = DateTime(2026);
      final memory = CatalogMemory(now: () => now);
      var changed = false;
      final cursors = <String?>[];
      Widget page() => MaterialApp(
        home: Scaffold(
          body: PagedCatalog<int>(
            memory: memory,
            cacheKey: 'feed',
            emptyTitle: 'empty',
            identity: (id) => '$id',
            load: (cursor) async {
              cursors.add(cursor);
              if (cursor != null)
                return CatalogPage(List.generate(30, (i) => i + 30), null);
              return CatalogPage(
                List.generate(30, (i) => changed ? i + 100 : i),
                'next',
              );
            },
            itemBuilder: (_, id, _) => Text('video-$id'),
          ),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      changed = true;
      now = now.add(const Duration(minutes: 6));
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.text('列表有更新，下拉刷新'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
        await tester.pumpAndSettle();
      }
      expect(cursors, [null, null, 'next']);
      expect(find.byType(FloatingActionButton), findsNothing);
      appScrollToTop.request();
      await tester.pumpAndSettle();
      expect(find.text('video-0'), findsOneWidget);
      expect(cursors.length, 3);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '6521 people load in bounded pages and build only visible cards',
    (tester) async {
      final cursors = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PagedCatalog<int>(
              people: true,
              emptyTitle: 'empty',
              identity: (id) => '$id',
              load: (cursor) async {
                cursors.add(cursor);
                final start = int.parse(cursor ?? '0');
                return CatalogPage(
                  List.generate(30, (index) => start + index),
                  '${start + 30}',
                );
              },
              itemBuilder: (_, id, _) => Text('person-$id'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(cursors, [null]);
      expect(find.textContaining('person-').evaluate().length, lessThan(30));
      for (var index = 0; index < 10; index++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
        await tester.pumpAndSettle();
      }
      expect(cursors.length, greaterThan(1));
      expect(cursors.toSet().length, cursors.length);
      expect(cursors.length * 30, lessThan(6521));
      expect(find.textContaining('person-').evaluate().length, lessThan(30));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed continuation waits for explicit retry and keeps existing items',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PagedCatalog<int>(
              emptyTitle: 'empty',
              identity: (id) => '$id',
              load: (cursor) async {
                calls++;
                if (calls == 2) throw const ApiException('offline');
                return calls == 1
                    ? const CatalogPage([1], 'next')
                    : const CatalogPage([1, 2], null);
              },
              itemBuilder: (_, id, _) => Text('video-$id'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('video-1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(calls, 2);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('video-1'), findsOneWidget);
      expect(find.text('video-2'), findsOneWidget);
      expect(find.text('已显示全部'), findsOneWidget);
      expect(calls, 3);
    },
  );

  testWidgets('inactive channels remain unloaded until selected', (
    tester,
  ) async {
    var calls = 0;
    Widget page(bool active) => MaterialApp(
      home: Scaffold(
        body: PagedCatalog<int>(
          active: active,
          emptyTitle: 'empty',
          identity: (id) => '$id',
          load: (_) async {
            calls++;
            return const CatalogPage([], null);
          },
          itemBuilder: (_, id, _) => Text('$id'),
        ),
      ),
    );
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('disposing a page safely ignores its outstanding response', (
    tester,
  ) async {
    final pending = Completer<CatalogPage<int>>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PagedCatalog<int>(
            emptyTitle: 'empty',
            identity: (id) => '$id',
            load: (_) => pending.future,
            itemBuilder: (_, id, _) => Text('$id'),
          ),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    pending.complete(const CatalogPage([1], null));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'remount uses session snapshot and preserves scroll without another request',
    (tester) async {
      final memory = CatalogMemory();
      var calls = 0;
      Widget page() => MaterialApp(
        home: Scaffold(
          body: PagedCatalog<int>(
            memory: memory,
            cacheKey: 'videos',
            emptyTitle: 'empty',
            identity: (id) => '$id',
            load: (_) async {
              calls++;
              return CatalogPage(List.generate(100, (i) => i), null);
            },
            itemBuilder: (_, id, _) => Text('video-$id'),
          ),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pumpAndSettle();
      final offset = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .pixels;
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .pixels,
        offset,
      );
    },
  );
  testWidgets(
    'offline pull refresh keeps loaded rows and explicit retry recovers',
    (tester) async {
      var offline = false, calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PagedCatalog<int>(
              emptyTitle: 'empty',
              identity: (id) => '$id',
              load: (_) async {
                calls++;
                if (offline) throw const ApiException('offline');
                return const CatalogPage([1, 2], null);
              },
              itemBuilder: (_, id, _) => Text('video-$id'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      offline = true;
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 500),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('video-1'), findsOneWidget);
      expect(find.text('更新失败，已保留当前内容'), findsOneWidget);
      expect(calls, 2);
      offline = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('video-1'), findsOneWidget);
      expect(calls, 3);
    },
  );
  testWidgets(
    'expired snapshot remains visible and changed order waits for user refresh',
    (tester) async {
      var now = DateTime(2026);
      final memory = CatalogMemory(now: () => now);
      final pending = Completer<CatalogPage<int>>();
      var calls = 0;
      Widget page() => MaterialApp(
        home: Scaffold(
          body: PagedCatalog<int>(
            memory: memory,
            cacheKey: 'videos',
            emptyTitle: 'empty',
            identity: (id) => '$id',
            load: (_) {
              calls++;
              return calls == 1
                  ? Future.value(const CatalogPage([1, 2], null))
                  : pending.future;
            },
            itemBuilder: (_, id, _) => Text('video-$id'),
          ),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      now = now.add(const Duration(minutes: 6));
      await tester.pumpWidget(page());
      await tester.pump();
      expect(find.text('video-1'), findsOneWidget);
      expect(calls, 2);
      pending.complete(const CatalogPage([3, 1], null));
      await tester.pumpAndSettle();
      expect(find.text('video-1'), findsOneWidget);
      expect(find.text('video-3'), findsNothing);
      expect(find.text('列表有更新，下拉刷新'), findsOneWidget);
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 500),
        1000,
      );
      await tester.pumpAndSettle();
      expect(find.text('video-3'), findsOneWidget);
      expect(find.text('video-2'), findsNothing);
    },
  );
  testWidgets(
    'editing and deleting reconcile existing cached rows without rebuilding the grid',
    (tester) async {
      final memory = CatalogMemory();
      final old = VideoRecord.fromJson({'id': 'a', 'title': 'old'});
      final keep = VideoRecord.fromJson({'id': 'b', 'title': 'keep'});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PagedCatalog<VideoRecord>(
              memory: memory,
              cacheKey: 'videos',
              emptyTitle: 'empty',
              identity: (video) => video.id,
              load: (_) async => CatalogPage([old, keep], null),
              itemBuilder: (_, video, _) => Text(video.title),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final updated = VideoRecord.fromJson({'id': 'a', 'title': 'edited'});
      memory.updateVideo('a', {'id': 'a', 'title': 'edited'}, updated);
      await tester.pumpAndSettle();
      expect(find.text('edited'), findsOneWidget);
      expect(find.text('old'), findsNothing);
      memory.updateVideo(
        'a',
        {'title': 'patched'},
        <String, dynamic>{'title': 'patched'},
      );
      await tester.pumpAndSettle();
      expect(find.text('patched'), findsOneWidget);
      memory.removeVideo('a');
      await tester.pumpAndSettle();
      expect(find.text('patched'), findsNothing);
      expect(find.text('keep'), findsOneWidget);
    },
  );
}
