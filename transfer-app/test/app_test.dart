import 'dart:io';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/app.dart';
import 'package:imagefind_transfer/src/transfer_standby.dart';

void main() {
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
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (_) async => null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/transfers'), (
          call,
        ) async {
          if (call.method == 'settings') return {'cellular': false};
          if (call.method == 'snapshot')
            return {
              'parallelFiles': 2,
              'totalProgress': {
                'count': 2,
                'completed': 1,
                'failed': 0,
                'percent': 50,
                'totalBytes': 1073742848,
                'doneBytes': 536871936,
                'bytesPerSecond': 1048576,
                'indeterminate': false,
              },
              'tasks': [
                {
                  'id': 'demo-upload',
                  'name': '演示视频.mp4',
                  'kind': 'upload',
                  'size': 1073741824,
                  'done': 536870912,
                  'status': 'uploading',
                  'speed': 1048576,
                },
                {
                  'id': 'demo-duplicate',
                  'name': '演示重复视频.mp4',
                  'kind': 'upload',
                  'size': 1024,
                  'done': 1024,
                  'status': 'deduplicated',
                  'existing_path': '旅行/演示重复视频.mp4',
                },
              ],
            };
          return null;
        });
  });
  testWidgets(
    'standby entry belongs to transfers and preserves the selected page',
    (tester) async {
      final displayCalls = <String>[];
      const display = MethodChannel('imagefind/transfer_awake');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(display, (call) async {
            displayCalls.add(call.method);
            return call.method == 'get' ? false : null;
          });
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      expect(find.byTooltip('黑屏挂机'), findsNothing);
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('黑屏挂机'));
      await tester.pumpAndSettle();
      expect(find.byType(TransferStandby), findsOneWidget);
      expect(displayCalls, contains('enterProtection'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(TransferStandby), findsNothing);
      expect(find.byTooltip('黑屏挂机'), findsOneWidget);
      expect(find.text('演示视频.mp4'), findsWidgets);
      expect(displayCalls.last, 'exitProtection');
      await tester.pumpWidget(const SizedBox());
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(display, null);
    },
  );
  testWidgets(
    'saved system password and cloud authorization restore masked after restart',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'transfer_login': jsonEncode({
          'root': 'https://nas.test',
          'password': 'saved-password',
        }),
        'transfer_cloud': jsonEncode({
          'account': '139-test-account',
          'authorization': 'saved-cloud-authorization',
        }),
      });
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接媒体库'));
      await tester.pumpAndSettle();
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      expect(fields[0].controller!.text, 'https://nas.test');
      expect(fields[1].controller!.text, 'saved-password');
      expect(fields[1].obscureText, true);
      await tester.scrollUntilVisible(
        find.text('中国移动云盘'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('139-test-account'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('retained UI polls only while resumed', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'transfer_binding': jsonEncode({'binding_id': 'binding'}),
    });
    var refreshes = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('imagefind/transfers'), (
          call,
        ) async {
          if (call.method == 'settings') return {'cellular': false};
          if (call.method == 'snapshot') return {'tasks': []};
          if (call.method == 'command' &&
              (call.arguments as Map)['action'] == 'refresh')
            refreshes++;
          return null;
        });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const TransferApp());
    await tester.pumpAndSettle();
    final before = refreshes;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 16));
    expect(refreshes, before);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 16));
    expect(refreshes, before + 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline validation preserves saved session, binding and tasks', (
    tester,
  ) async {
    final session = jsonEncode({
      'root': 'https://nas.test',
      'session': {
        'session_token': 'saved-session',
        'csrf_token': 'saved-csrf',
        'refresh_token': 'saved-refresh',
      },
    });
    final binding = jsonEncode({
      'binding_id': 'binding',
      'source_id': 'source',
      'cloud_root_id': 'root',
    });
    FlutterSecureStorage.setMockInitialValues({
      'transfer_system': session,
      'transfer_binding': binding,
      'transfer_cloud': jsonEncode({
        'account': '139-offline',
        'authorization': 'offline-auth',
      }),
    });
    await tester.pumpWidget(const TransferApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('传输').last);
    await tester.pumpAndSettle();
    expect(find.text('演示视频.mp4'), findsOneWidget);
    const storage = FlutterSecureStorage();
    expect(await storage.read(key: 'transfer_system'), session);
    expect(await storage.read(key: 'transfer_binding'), binding);
    expect(await storage.read(key: 'transfer_cloud'), isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'system back returns to files and paused tasks have bulk resume',
    (tester) async {
      final commands = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'settings') return {'cellular': false};
              if (call.method == 'snapshot')
                return {
                  'tasks': [
                    {
                      'id': 'p',
                      'name': '暂停任务.mp4',
                      'kind': 'upload',
                      'status': 'paused',
                      'size': 10,
                      'done': 5,
                    },
                  ],
                };
              if (call.method == 'command') {
                commands.add((call.arguments as Map)['action'] as String);
                return <String, dynamic>{};
              }
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsNothing);
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全部继续'));
      await tester.pumpAndSettle();
      expect(commands, contains('resumeAll'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('授权本机目录'), findsOneWidget);
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('授权本机目录'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'grouped tasks keep children collapsed and fit dark large-text screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'settings') return {'cellular': false};
              if (call.method == 'snapshot')
                return {
                  'tasks': [
                    {
                      'id': 'p',
                      'name': '需要保留目录层级的长文件夹名称',
                      'kind': 'file',
                      'status': 'paused',
                      'size': 100,
                      'done': 50,
                    },
                    {
                      'id': 'c',
                      'name': 'child.mp4',
                      'file_parent': 'p',
                      'kind': 'upload',
                      'status': 'paused',
                      'size': 100,
                      'done': 50,
                    },
                  ],
                };
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      expect(find.text('1 项任务'), findsOneWidget);
      expect(find.text('child.mp4'), findsNothing);
      await tester.tap(find.text('1 个子任务'));
      await tester.pumpAndSettle();
      expect(find.text('child.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'expanded group shows all files under attention filter and keeps round total',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'snapshot')
                return {
                  'totalProgress': {
                    'count': 2,
                    'completed': 0,
                    'failed': 1,
                    'totalBytes': 100,
                    'doneBytes': 20,
                    'percent': 20,
                    'bytesPerSecond': 0,
                    'indeterminate': false,
                  },
                  'tasks': [
                    {
                      'id': 'parent',
                      'kind': 'file',
                      'name': '目录',
                      'status': 'partial_failed',
                      'size': 100,
                      'done': 20,
                      'failed_children': 1,
                    },
                    {
                      'id': 'a',
                      'kind': 'upload',
                      'file_parent': 'parent',
                      'name': 'failed.mp4',
                      'status': 'failed',
                      'size': 20,
                      'done': 20,
                    },
                    {
                      'id': 'b',
                      'kind': 'upload',
                      'file_parent': 'parent',
                      'name': 'waiting.mp4',
                      'status': 'queued',
                      'size': 80,
                      'done': 0,
                    },
                  ],
                };
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('待处理 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 个子任务'));
      await tester.pumpAndSettle();
      expect(find.text('failed.mp4'), findsOneWidget);
      expect(find.text('waiting.mp4'), findsOneWidget);
      expect(find.textContaining('本轮传输 · 0/2'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'bulk resume reports server mismatch without blaming the cloud account',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'settings') return {'cellular': false};
              if (call.method == 'snapshot')
                return {
                  'tasks': [
                    {
                      'id': 'p',
                      'name': '暂停任务.mp4',
                      'kind': 'upload',
                      'status': 'paused',
                    },
                  ],
                };
              if (call.method == 'command')
                return {
                  'skipped': 317,
                  'resumed': 0,
                  'blocked_reasons': {'server': 317},
                };
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全部继续'));
      await tester.pumpAndSettle();
      expect(find.textContaining('需连接任务原服务器 317 个'), findsOneWidget);
      expect(find.textContaining('需切换任务所属云盘账号'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'logged-out setup disables binding and cloud authorization expands safely',
    (tester) async {
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('连接媒体库'));
      await tester.pumpAndSettle();
      expect(find.text('退出系统'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('绑定媒体库目录'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('绑定媒体库目录'));
      await tester.pumpAndSettle();
      final bindButton = find.widgetWithText(FilledButton, '验证并绑定目录');
      expect(tester.widget<FilledButton>(bindButton).onPressed, isNull);
      expect(find.text('请先登录 ImageFind 系统'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('中国移动云盘'),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('中国移动云盘')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('中国移动云盘'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 3; i++) {
        await tester.scrollUntilVisible(
          find.text('使用已有授权'),
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.text('使用已有授权')),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('使用已有授权'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue controls act only on eligible rows and selection hides row actions',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final calls = <Map<dynamic, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'settings') return <String, dynamic>{};
              if (call.method == 'snapshot')
                return {
                  'tasks': [
                    for (final item in [
                      ('a', 'uploading'),
                      ('p', 'paused'),
                      ('f', 'failed'),
                      ('d', 'completed'),
                    ])
                      {
                        'id': item.$1,
                        'name': '${item.$1}.mp4',
                        'kind': 'upload',
                        'status': item.$2,
                        'size': 10,
                        'done': 2,
                      },
                  ],
                };
              if (call.method == 'command') {
                calls.add(Map.from(call.arguments as Map));
                return <String, dynamic>{};
              }
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      for (final label in ['全部 4', '进行中 1', '待处理 2', '已完成 1']) {
        expect(find.text(label).hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byTooltip('全部暂停'));
      await tester.pumpAndSettle();
      expect(calls.last['action'], 'pauseAll');
      expect(calls.last['keys'], ['a']);
      await tester.tap(find.byTooltip('全部继续'));
      await tester.pumpAndSettle();
      expect(calls.last['keys'], ['p']);
      await tester.tap(find.byTooltip('重试全部失败任务'));
      await tester.pumpAndSettle();
      expect(calls.last['action'], 'retryFailedAll');
      expect(calls.last['keys'], ['f']);
      expect(calls.last.containsKey('key'), false);
      await tester.longPress(find.text('a.mp4'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('任务操作'), findsNothing);
      expect(find.byTooltip('暂停'), findsNothing);
      IconButton button(String label) => tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == label,
        ),
      );
      expect(button('暂停所选').onPressed, isNotNull);
      expect(button('继续所选').onPressed, isNull);
      expect(button('重试所选失败').onPressed, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'settings subpages return to their summary and show host build identity',
    (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async => switch (call.method) {
              'settings' => {
                'versionName': '0.1.13',
                'versionCode': 11101,
                'sourceCommit': '123456789abcdef',
              },
              'snapshot' => {'tasks': []},
              _ => null,
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.text('连接媒体库'));
      await tester.pumpAndSettle();
      expect(find.text('系统连接'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('传输偏好'), findsOneWidget);
      await tester.tap(find.text('关于'));
      await tester.pumpAndSettle();
      expect(find.text('0.1.13 · 11101'), findsOneWidget);
      expect(find.text('12345678'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'clearing history reports local failures and never schedules networking',
    (tester) async {
      var schedules = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('imagefind/transfers'),
            (call) async {
              if (call.method == 'settings') return <String, dynamic>{};
              if (call.method == 'snapshot')
                return {
                  'tasks': [
                    {
                      'id': 'done',
                      'name': 'done.mp4',
                      'kind': 'upload',
                      'status': 'registered',
                      'video_id': 'video',
                      'organization_status': 'completed',
                    },
                  ],
                };
              if (call.method == 'schedule') schedules++;
              if (call.method == 'command')
                return {
                  'cleared': 0,
                  'pending': 0,
                  'failed': ['done'],
                };
              return null;
            },
          );
      await tester.pumpWidget(const TransferApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('传输').last);
      await tester.pumpAndSettle();
      final before = schedules;
      await tester.tap(find.byTooltip('传输操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空历史'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空历史').last);
      await tester.pumpAndSettle();
      expect(schedules, before);
      expect(find.textContaining('1 条本机清理未完成'), findsOneWidget);
      expect(find.textContaining('联网'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [
    const Size(390, 844),
    const Size(840, 1000),
    const Size(320, 700),
  ]) {
    testWidgets(
      'native screens fit ${size.width} viewport and capture review images',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(key: key, child: const TransferApp()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('设置').last);
        await tester.pumpAndSettle();
        expect(find.text('连接媒体库'), findsOneWidget);
        expect(tester.takeException(), isNull);
        Future<void> capture(String name) async {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await boundary.toImage(pixelRatio: 1);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            final folder = Directory('../dist/transfer-app-ui')
              ..createSync(recursive: true);
            await File(
              '${folder.path}/$name-${size.width.toInt()}.png',
            ).writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
        }

        await capture('settings');
        await tester.tap(find.text('连接媒体库'));
        await tester.pumpAndSettle();
        expect(find.text('系统连接'), findsOneWidget);
        await capture('connections');
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('传输偏好'));
        await tester.pumpAndSettle();
        await capture('preferences');
        await tester.tap(find.text('传输').last);
        await tester.pumpAndSettle();
        expect(find.text('直传移动云盘'), findsOneWidget);
        expect(find.text('库内已有，已跳过'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture('transfers');
        await tester.tap(find.text('演示重复视频.mp4'));
        await tester.pumpAndSettle();
        expect(find.text('已有位置：旅行/演示重复视频.mp4'), findsOneWidget);
        await capture('transfer-details');
        await tester.tap(find.text('演示重复视频.mp4'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('传输操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('选择任务'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('全选'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture('transfers-selected');
        await tester.tap(find.byTooltip('退出选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('文件').last);
        await tester.pumpAndSettle();
        expect(find.text('授权本机目录'), findsOneWidget);
        expect(find.byTooltip('切换位置'), findsWidgets);
        expect(tester.takeException(), isNull);
        await capture('files');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
