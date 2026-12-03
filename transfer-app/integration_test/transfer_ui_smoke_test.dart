import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:imagefind_transfer/main.dart' as app;
import 'package:imagefind_transfer/src/queue_store.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native shell retains navigation and removes offline history locally',
    (tester) async {
      final store = await QueueStore.open();
      const done = 'native-audit-completed', paused = 'native-audit-paused';
      store.put({
        'id': done,
        'kind': 'local',
        'name': '周末旅行.mp4',
        'status': 'completed',
        'size': 1048576,
        'done': 1048576,
      });
      store.put({
        'id': paused,
        'kind': 'local',
        'name': '家庭影像备份.mp4',
        'status': 'paused',
        'size': 2097152,
        'done': 1048576,
      });
      store.close();
      const host = MethodChannel('imagefind/transfers');
      Future<void> until(bool Function() ready, String reason) async {
        final deadline = DateTime.now().add(const Duration(seconds: 30));
        while (!ready() && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(ready(), isTrue, reason: reason);
      }

      Future<void> capture(String name) async {
        final data = await binding.takeScreenshot(name);
        final directory = await getApplicationSupportDirectory();
        await File(
          '${directory.path}/$name.png',
        ).writeAsBytes(data, flush: true);
        debugPrint('NATIVE_TRANSFER_CAPTURE $name');
      }

      try {
        app.main();
        await tester.pump();
        await until(
          () => find.text('文件').evaluate().isNotEmpty,
          'native shell ready',
        );
        await binding.convertFlutterSurfaceToImage();
        await tester.pump();
        await capture('native-transfer-files');
        await tester.tap(find.text('传输').last);
        await until(
          () => find.text('周末旅行.mp4').evaluate().isNotEmpty,
          'real worker snapshot',
        );
        await capture('native-transfer-tasks');
        await tester.tap(find.text('设置').last);
        await tester.pumpAndSettle();
        await capture('native-transfer-settings');
        final info = await host.invokeMapMethod<String, dynamic>('settings');
        expect(info?['versionName'], '0.1.14');
        expect((info?['versionCode'] as num?)?.toInt(), greaterThan(10801));
        await tester.tap(find.text('连接媒体库').last);
        await tester.pumpAndSettle();
        await capture('native-transfer-connection');
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('关于').last);
        await tester.pumpAndSettle();
        await capture('native-transfer-about');
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        final result = await host.invokeMapMethod<String, dynamic>('command', {
          'action': 'clearHistory',
          'keys': [done, paused],
        });
        expect(result?['cleared'], 1);
        expect(result?['pending'], 0);
        final verify = await QueueStore.open();
        expect(verify.get(done), isNull);
        expect(verify.get(paused)?['status'], 'paused');
        verify.close();
        await tester.tap(find.text('传输').last);
        await until(
          () =>
              find.text('周末旅行.mp4').evaluate().isEmpty &&
              find.text('家庭影像备份.mp4').evaluate().isNotEmpty,
          'removed history must not return',
        );
        expect(find.text('家庭影像备份.mp4'), findsOneWidget);
        expect(find.text('清理失败，联网后自动重试'), findsNothing);
        expect(tester.takeException(), isNull);
        debugPrint('NATIVE_TRANSFER_LOCAL_CLEAR_PASS');
      } finally {
        await host.invokeMethod('command', {
          'action': 'deleteTasks',
          'keys': [done, paused],
          'delete_local': false,
        });
        await tester.pumpWidget(const SizedBox());
      }
    },
  );
}
