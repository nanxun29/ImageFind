import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/external_media.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/screens/offline_screen.dart';
import 'package:imagefind_mobile/src/state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late File file;
  final calls = <MethodCall>[];
  Completer<void>? opened;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('external-media-');
    file = await File('${directory.path}/movie.mp4').writeAsBytes([1, 2, 3]);
    calls.clear();
    opened = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ExternalMedia.channel, (call) async {
          calls.add(call);
          opened?.complete();
          return null;
        });
  });
  tearDown(() async {
    await directory.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ExternalMedia.channel, null);
  });
  test(
    'existing download is handed to the native chooser without copying',
    () async {
      await ExternalMedia.open(file.path, '本机视频.mp4');
      expect(calls.single.method, 'open');
      expect(calls.single.arguments, {'path': file.path, 'name': '本机视频.mp4'});
      expect(await file.readAsBytes(), [1, 2, 3]);
    },
  );
  test('missing file is rejected before contacting another app', () async {
    await file.delete();
    await expectLater(
      ExternalMedia.open(file.path, 'missing'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'missing'),
      ),
    );
    expect(calls, isEmpty);
  });
  testWidgets(
    'completed offline row exposes external open without API access',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            offlineEntriesProvider.overrideWith(
              (ref) => Stream.value([
                OfflineEntry(
                  videoId: 'ready',
                  title: '本机视频',
                  localPath: file.path,
                  bytesDownloaded: 3,
                  status: 'completed',
                  updatedAt: DateTime(2026),
                ),
                OfflineEntry(
                  videoId: 'pending',
                  title: '未完成',
                  localPath: file.path,
                  bytesDownloaded: 1,
                  status: 'downloading',
                  updatedAt: DateTime(2026),
                ),
              ]),
            ),
            apiProvider.overrideWith(
              (ref) => throw StateError('Must remain offline'),
            ),
          ],
          child: const MaterialApp(home: OfflineScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('未完成'), findsNothing);
      await tester.tap(find.byTooltip('下载文件操作'));
      await tester.pumpAndSettle();
      expect(find.text('用其他应用打开'), findsOneWidget);
      final menu = tester.widget<PopupMenuButton<String>>(
        find.byType(PopupMenuButton<String>),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        opened = Completer<void>();
        menu.onSelected!('external');
        await opened!.future.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(calls.single.arguments, {'path': file.path, 'name': '本机视频'});
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final failure in ['no_handler', 'encrypted']) {
    testWidgets('native $failure produces an actionable error', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ExternalMedia.channel, (_) async {
            throw PlatformException(
              code: failure,
              message: failure == 'no_handler' ? '请先安装播放器' : '请重新下载完成后打开',
            );
          });
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => openDownloadedMedia(
                  context,
                  path: file.path,
                  name: 'movie',
                ),
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );
      final context = tester.element(find.text('OPEN'));
      await tester.runAsync(
        () => openDownloadedMedia(context, path: file.path, name: 'movie'),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(failure == 'no_handler' ? '请先安装播放器' : '请重新下载完成后打开'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
