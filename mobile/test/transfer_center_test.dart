import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/workbench_screens.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/transfer_feed.dart';
import 'package:imagefind_mobile/src/transfer_services.dart';
import 'package:imagefind_mobile/src/transfer_tile.dart';
import 'upload_test_support.dart';
import 'package:imagefind_mobile/src/upload_api.dart';

class TestFeed extends TransferFeedController {
  TestFeed()
    : super(
        api: () => FakeUploadApi(),
        deviceTasks: () => [],
        onHandedOff: (_) {},
        observeLifecycle: false,
      ) {
    state = TransferFeedState(
      uploads: [
        for (var i = 0; i < 40; i++)
          UploadRow(
            key: 'server:$i',
            uploadId: '$i',
            filename: '55589-$i.mp4',
            status: 'completed',
            progress: 1,
            sizeBytes: 441000000,
            bytesSent: 441000000,
            stageLabel: '已加入媒体库，AI 已排队',
            error: '上传完成，AI 识别已独立排队',
          ),
      ],
      total: 40,
    );
  }
}

class CleanupApi extends ImageFindApi {
  CleanupApi() : super(const FlutterSecureStorage());
  final calls = <String>[];
  @override
  Future<UploadPage> uploadPage({int page = 1, int pageSize = 20}) async =>
      UploadPage.empty;
  @override
  Future<void> delete(String path) async {
    calls.add('DELETE $path');
  }

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    calls.add('POST $path');
    return {};
  }
}

class EmptyFeed extends TestFeed {
  EmptyFeed() {
    state = const TransferFeedState(loading: false);
  }
  @override
  void refreshNow() {}
}

void main() {
  testWidgets('download row separates playback, quick action and more', (
    tester,
  ) async {
    var played = 0, more = 0, paused = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TransferTile(
            title: 'movie',
            subtitle: '下载中',
            cover: const SizedBox(width: 88),
            onTap: () => played++,
            onSelect: () {},
            onMore: () => more++,
            action: () => paused++,
            actionIcon: Icons.pause,
            actionLabel: '暂停下载',
          ),
        ),
      ),
    );
    await tester.tap(find.text('movie'));
    await tester.tap(find.byTooltip('更多'));
    await tester.tap(find.byTooltip('暂停下载'));
    expect([played, more, paused], [1, 1, 1]);
  });

  testWidgets(
    'progress updates one row without rebuilding list or other rows',
    (tester) async {
      final feed = _LiveFeed();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiProvider.overrideWithValue(CleanupApi()),
            transferFeedProvider.overrideWith((ref) => feed),
            offlineDownloadsProvider.overrideWith((ref) => Stream.value([])),
            hiddenDownloadHistoryProvider.overrideWith(
              (ref) => Stream.value(<String>{}),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: TransferCenter(
                serverDownloads: const [],
                downloadError: null,
                onReload: _noop,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final list = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      final other = tester.widget<TransferTile>(
        find.byWidgetPredicate(
          (w) => w is TransferTile && w.key == const ValueKey('device:other'),
        ),
      );
      feed.progress(60);
      await tester.pump();
      expect(
        identical(
          list,
          tester.widget<CustomScrollView>(find.byType(CustomScrollView)),
        ),
        isTrue,
      );
      expect(
        identical(
          other,
          tester.widget<TransferTile>(
            find.byWidgetPredicate(
              (w) =>
                  w is TransferTile && w.key == const ValueKey('device:other'),
            ),
          ),
        ),
        isTrue,
      );
      expect(
        tester
            .widget<TransferTile>(
              find.byWidgetPredicate(
                (w) =>
                    w is TransferTile &&
                    w.key == const ValueKey('device:active'),
              ),
            )
            .progress,
        0.6,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final scope in ['所有', '已完成', '失败'])
    testWidgets(
      'cleanup $scope requires confirmation and uses the correct task set',
      (tester) async {
        final api = CleanupApi();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiProvider.overrideWithValue(api),
              transferFeedProvider.overrideWith((ref) => EmptyFeed()),
              offlineDownloadsProvider.overrideWith((ref) => Stream.value([])),
              hiddenDownloadHistoryProvider.overrideWith(
                (ref) => Stream.value(<String>{}),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: TransferCenter(
                  serverDownloads: [
                    {'id': 'active', 'name': '活动下载', 'status': 'downloading'},
                    {'id': 'complete', 'name': '已完成下载', 'status': 'completed'},
                    {'id': 'failed', 'name': '失败下载', 'status': 'failed'},
                  ],
                  downloadError: null,
                  onReload: _noop,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('清理任务'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('清理$scope任务'));
        await tester.pumpAndSettle();
        expect(api.calls, isEmpty);
        expect(
          find.textContaining(scope == '所有' ? '其中 1 项未结束' : '将清理 1 项'),
          findsOneWidget,
        );
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        expect(api.calls, isEmpty);
        await tester.tap(find.byTooltip('清理任务'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('清理$scope任务'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认清理'));
        await tester.pumpAndSettle();
        expect(
          api.calls,
          scope == '所有'
              ? [
                  'DELETE downloads/active',
                  'POST downloads/complete/clear-history',
                  'POST downloads/failed/clear-history',
                ]
              : scope == '已完成'
              ? ['POST downloads/complete/clear-history']
              : ['POST downloads/failed/clear-history'],
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

  testWidgets(
    'history is compact, lazy, selectable; diagnostics only appear in the sheet',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiProvider.overrideWithValue(
              ImageFindApi(const FlutterSecureStorage()),
            ),
            transferFeedProvider.overrideWith((ref) => TestFeed()),
            offlineDownloadsProvider.overrideWith((ref) => Stream.value([])),
            hiddenDownloadHistoryProvider.overrideWith(
              (ref) => Stream.value(<String>{}),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: TransferCenter(
                serverDownloads: [],
                downloadError: null,
                onReload: _noop,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('已加入媒体库'), findsNothing);
      expect(find.byType(TransferTile).evaluate().length, lessThan(25));
      await tester.tap(find.text('55589-0.mp4'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已加入媒体库'), findsOneWidget);
      expect(find.text('清理任务记录'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('多选'));
      await tester.pump();
      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 40 项'), findsOneWidget);
      await tester.tap(find.text('批量操作'));
      await tester.pumpAndSettle();
      for (final action in ['暂停', '继续', '重试', '取消', '清理上传记录']) {
        expect(find.text(action), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('long names and enlarged type fit narrow transfer rows', (
    tester,
  ) async {
    for (final width in [320.0, 390.0, 768.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 800),
                    textScaler: const TextScaler.linear(2),
                  ),
                  child: TransferTile(
                    transport: 'direct',
                    title: '很长的视频文件名'.padRight(120, '长'),
                    subtitle: '421 MB · 已完成',
                    cover: const SizedBox(width: 88, height: 58),
                    onTap: _noop,
                    onSelect: _noop,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: '$width');
    }
  });
}

void _noop() {}

class _LiveFeed extends TestFeed {
  _LiveFeed() {
    state = const TransferFeedState(
      uploads: [
        UploadRow(
          key: 'device:active',
          filename: 'active.mp4',
          status: 'uploading',
          progress: .1,
          sizeBytes: 100,
          bytesSent: 10,
        ),
        UploadRow(
          key: 'device:other',
          filename: 'other.mp4',
          status: 'completed',
          progress: 1,
          sizeBytes: 100,
          bytesSent: 100,
        ),
      ],
    );
  }
  void progress(int bytes) {
    state = state.copyWith(
      uploads: [
        UploadRow(
          key: 'device:active',
          filename: 'active.mp4',
          status: 'uploading',
          progress: bytes / 100,
          sizeBytes: 100,
          bytesSent: bytes,
        ),
        state.uploads[1],
      ],
    );
  }
}
