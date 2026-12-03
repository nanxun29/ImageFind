import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:imagefind_transfer/src/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:imagefind_transfer/src/dual_pane.dart';
import 'package:imagefind_transfer/src/system_api.dart';

class TestApi extends TransferApi {
  @override
  Future<Map<String, dynamic>> map(
    String path, {
    String method = 'GET',
    dynamic data,
  }) async {
    final uri = Uri.parse(path);
    if (uri.queryParameters['collection_id'] == null)
      return {
        'items': [
          {
            'id': 'a',
            'kind': 'collection',
            'name': '旅行合集',
            'collection_id': 'a',
          },
        ],
        'more': false,
      };
    return {
      'items': [
        {
          'id': 'v',
          'item_id': 'item-v',
          'kind': 'video',
          'name': '云端视频.mp4',
          'video_id': 'v',
          'size_bytes': 10,
        },
      ],
      'more': false,
    };
  }
}

void main() {
  test('upload uses the selected cloud pane and its complete group path', () {
    final state = DualPaneBrowserState();
    final left = state.panes[0], right = state.panes[1];
    right.restore({
      'local': false,
      'collection_id': 'travel',
      'parent_id': 'beach',
      'label': '海边',
      'path_label': '旅行 / 海边',
    });
    expect(state.uploadDestination['parent_id'], 'beach');
    expect(state.uploadDestination['label'], '旅行 / 海边');
    left.restore({'local': false, 'collection_id': 'family', 'label': '家庭'});
    expect(state.uploadDestination['collection_id'], 'family');
    state.active = 1;
    expect(state.uploadDestination['collection_id'], 'travel');
    for (final pane in state.panes) {
      pane.scroll.dispose();
    }
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font =
        Platform.environment['IMAGEFIND_TEST_FONT'] ??
        '${Platform.environment['SystemRoot']}/Fonts/msyh.ttc';
    if (await File(font).exists()) {
      final data = await File(font).readAsBytes();
      await (FontLoader(
        'Roboto',
      )..addFont(Future.value(ByteData.sublistView(data)))).load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagefind/saf'),
          (call) async => switch (call.method) {
            'isSupported' => true,
            'pickDirectory' => 'content://local',
            'directoryName' => '本机视频',
            'browseDirectory' => [
              {
                'uri': 'content://local/v',
                'kind': 'video',
                'name': '本机视频.mp4',
                'size': 10,
              },
            ],
            _ => null,
          },
        );
  });
  testWidgets(
    'panes navigate independently and upload targets the open cloud collection',
    (tester) async {
      final key = GlobalKey<DualPaneBrowserState>();
      List<Map<String, dynamic>>? chosen;
      Map<String, dynamic>? destination;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DualPaneBrowser(
              key: key,
              api: TestApi(),
              sourceId: 'source',
              onSetup: () {},
              onDestinationChanged: (_) {},
              onCollectionOperation: (_) async {},
              onTransfer: (rows, target, move) async {
                chosen = rows;
                destination = target;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('授权本机目录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('旅行合集'));
      await tester.pumpAndSettle();
      expect(find.text('本机视频.mp4'), findsOneWidget);
      expect(find.text('云端视频.mp4'), findsOneWidget);
      await tester.longPress(find.text('本机视频.mp4'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('云端视频.mp4'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('粘贴'));
      await tester.pumpAndSettle();
      expect(chosen!.single['uri'], 'content://local/v');
      expect(destination!['collection_id'], 'a');
      expect(destination!['source_local'], true);
      expect(key.currentState!.clipboardSource, isNull);
      expect(key.currentState!.clipboardRows, isEmpty);
      expect(key.currentState!.panes.expand((p) => p.selected), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'back clears selection before leaving the active directory and persists history',
    (tester) async {
      final key = GlobalKey<DualPaneBrowserState>();
      Widget browser() => MaterialApp(
        home: Scaffold(
          body: DualPaneBrowser(
            key: key,
            api: TestApi(),
            sourceId: 'source',
            onSetup: () {},
            onDestinationChanged: (_) {},
            onCollectionOperation: (_) async {},
            onTransfer: (_, _, _) async {},
          ),
        ),
      );
      await tester.pumpWidget(browser());
      await tester.pumpAndSettle();
      await tester.tap(find.text('旅行合集'));
      await tester.pumpAndSettle();
      final state = key.currentState!, p = key.currentState!.panes[1];
      state.active = 1;
      p.selected.add('item-v');
      await state.handleBack();
      await tester.pumpAndSettle();
      expect(p.selected, isEmpty);
      expect(p.collection, 'a');
      await state.persist();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(browser());
      await tester.pumpAndSettle();
      key.currentState!.active = 1;
      expect(key.currentState!.panes[1].history, isNotEmpty);
      await key.currentState!.handleBack();
      await tester.pumpAndSettle();
      expect(key.currentState!.panes[1].collection, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'new selections never reuse an earlier batch and cancellation retains clipboard',
    (tester) async {
      final browserKey = GlobalKey<DualPaneBrowserState>();
      final batches = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DualPaneBrowser(
              key: browserKey,
              api: TestApi(),
              sourceId: 'source',
              onSetup: () {},
              onDestinationChanged: (_) {},
              onCollectionOperation: (_) async {},
              onTransfer: (rows, target, move) async {},
              onFileOperation: (payload) async {
                batches.add(payload);
                return 'batch-${batches.length}';
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final state = browserKey.currentState!;
      void select(String filename, String collection) {
        final row = <String, dynamic>{
          'uri': 'content://local/$filename',
          'name': filename,
          'kind': 'video',
          'size': 10,
        };
        state.panes[0].restore({
          'local': true,
          'uri': 'content://local',
          'label': '本机',
        });
        state.panes[0].rows = [row];
        state.panes[0].selected.add(state.key(row));
        state.active = 0;
        state.copySelection(false);
        state.panes[1].restore({
          'local': false,
          'collection_id': collection,
          'label': collection,
        });
        state.active = 1;
      }

      select('a.mp4', 'collection-a');
      final first = state.paste();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Navigation or refresh while confirmation is open cannot retarget the job.
      state.panes[1].collection = 'changed-after-start';
      await tester.tap(find.text('加入任务').last);
      await tester.pumpAndSettle();
      await first;
      expect(
        (batches.single['file_target'] as Map)['collection_id'],
        'collection-a',
      );
      expect(state.clipboardRows, isEmpty);
      select('b.mp4', 'collection-b');
      final second = state.paste();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('加入任务').last);
      await tester.pumpAndSettle();
      await second;
      expect((batches[1]['file_entries'] as List).map((r) => r['name']), [
        'b.mp4',
      ]);
      expect((batches[0]['file_entries'] as List).map((r) => r['name']), [
        'a.mp4',
      ]);
      expect(
        (batches[1]['file_target'] as Map)['collection_id'],
        'collection-b',
      );
      select('cancel.mp4', 'collection-c');
      final cancelled = state.paste();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await cancelled;
      expect(batches.length, 2);
      expect(state.clipboardRows.single['name'], 'cancel.mp4');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a provider without parent lookup can still browse and does not exit on back',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            if (call.method == 'isSupported') return true;
            if (call.method == 'pickDirectory')
              return 'content://provider/root';
            if (call.method == 'directoryName') return 'provider';
            if (call.method == 'documentParent')
              throw PlatformException(
                code: 'unsupported',
                message: 'provider cannot resolve parent',
              );
            if (call.method == 'browseDirectory')
              return [
                {
                  'uri': 'content://provider/file',
                  'kind': 'file',
                  'name': 'readable.txt',
                },
              ];
            return null;
          });
      final key = GlobalKey<DualPaneBrowserState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DualPaneBrowser(
              key: key,
              api: TestApi(),
              sourceId: 'source',
              onSetup: () {},
              onDestinationChanged: (_) {},
              onCollectionOperation: (_) async {},
              onTransfer: (_, _, _) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('授权本机目录'));
      await tester.pumpAndSettle();
      expect(find.text('readable.txt'), findsOneWidget);
      key.currentState!.active = 0;
      expect(key.currentState!.canHandleBack, true);
      await key.currentState!.handleBack();
      await tester.pumpAndSettle();
      expect(find.text('readable.txt'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'phone defaults to one pane and can restore both panes without losing location',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey<DualPaneBrowserState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DualPaneBrowser(
              key: key,
              api: TestApi(),
              sourceId: 'source',
              onSetup: () {},
              onDestinationChanged: (_) {},
              onCollectionOperation: (_) async {},
              onTransfer: (_, _, _) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('授权本机目录'), findsOneWidget);
      expect(find.text('旅行合集'), findsNothing);
      await tester.tap(find.byTooltip('切换位置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('媒体库').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('旅行合集'));
      await tester.pumpAndSettle();
      expect(find.text('云端视频.mp4'), findsOneWidget);
      await tester.tap(find.byTooltip('本栏工具'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换双栏'));
      await tester.pumpAndSettle();
      expect(find.text('授权本机目录'), findsOneWidget);
      expect(find.text('云端视频.mp4'), findsOneWidget);
      expect(key.currentState!.panes[1].collection, 'a');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final spec in [
    (320.0, true, 1.4),
    (390.0, false, 1.0),
    (840.0, false, 1.0),
  ]) {
    testWidgets(
      'populated panes fit ${spec.$1}, dark=${spec.$2}, scale=${spec.$3}',
      (tester) async {
        tester.view.physicalSize = Size(spec.$1, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildTheme(
                spec.$2 ? Brightness.dark : Brightness.light,
                TargetPlatform.android,
              ),
              home: MediaQuery(
                data: MediaQueryData(
                  size: Size(spec.$1, 800),
                  textScaler: TextScaler.linear(spec.$3),
                ),
                child: Scaffold(
                  body: DualPaneBrowser(
                    api: TestApi(),
                    sourceId: 'source',
                    onSetup: () {},
                    onDestinationChanged: (_) {},
                    onCollectionOperation: (_) async {},
                    onTransfer: (_, _, _) async {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('授权本机目录'));
        await tester.pumpAndSettle();
        if (spec.$1 < 720) {
          expect(find.text('本机视频.mp4'), findsOneWidget);
          expect(find.text('旅行合集'), findsNothing);
          await tester.tap(find.byTooltip('切换位置'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('媒体库').last);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('旅行合集'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final image =
              await (key.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 1);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final directory = Directory('../dist/transfer-app-ui')
            ..createSync(recursive: true);
          await File(
            '${directory.path}/dual-populated-${spec.$1.toInt()}.png',
          ).writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
