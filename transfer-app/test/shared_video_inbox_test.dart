import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/shared_video_inbox.dart';

void main() {
  testWidgets(
    'shared videos wait for confirmation and acknowledge after import',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      var acknowledged = false;
      var imported = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            if (call.method == 'takeSharedVideos')
              return acknowledged
                  ? null
                  : [
                      {
                        'uri': '/private/import/video.mp4',
                        'name': '分享视频.mp4',
                        'size': 12,
                      },
                    ];
            if (call.method == 'ackSharedVideos') acknowledged = true;
            return null;
          });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SharedVideoInbox(
              onImport: (rows) async {
                expect(rows.single['size'], 12);
                imported = true;
              },
              child: const Text('媒体库'),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('导入 1 个分享视频'), findsOneWidget);
      expect(imported, false);
      expect(acknowledged, false);
      await tester.tap(find.text('选择上传位置'));
      await tester.pumpAndSettle();
      expect(imported, true);
      expect(acknowledged, true);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
