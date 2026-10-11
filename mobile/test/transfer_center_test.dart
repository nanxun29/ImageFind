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

void main() {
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
      expect(find.text('删除任务'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('多选'));
      await tester.pump();
      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 40 项'), findsOneWidget);
      await tester.tap(find.text('批量操作'));
      await tester.pumpAndSettle();
      for (final action in ['暂停', '继续', '重试', '取消', '删除']) {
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
