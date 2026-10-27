import 'dart:io';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = Platform.environment['IMAGEFIND_TEST_FONT'];
    if (font != null) {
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
        expect(find.text('系统连接'), findsOneWidget);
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
        await tester.tap(find.text('传输').last);
        await tester.pumpAndSettle();
        expect(find.text('直传移动云盘'), findsOneWidget);
        expect(find.text('库内已有，已跳过'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture('transfers');
        await tester.tap(find.text('选择').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选').last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture('transfers-selected');
        await tester.tap(find.text('取消选择').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('文件').last);
        await tester.pumpAndSettle();
        expect(find.text('授权本机目录'), findsOneWidget);
        expect(find.text('云端合集'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await capture('files');
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
