import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/overlay_sheet.dart';
import 'package:imagefind_mobile/src/playback_buffer.dart';

void main() {
  test('buffer percentage follows current position, tail and reset', () {
    expect(
      playbackBufferPercent(
        const Duration(seconds: 10),
        const Duration(seconds: 100),
        const Duration(milliseconds: 11500),
      ),
      50,
    );
    expect(
      playbackBufferPercent(
        const Duration(seconds: 99),
        const Duration(seconds: 100),
        const Duration(milliseconds: 99500),
      ),
      50,
    );
    expect(
      playbackBufferPercent(
        const Duration(seconds: 50),
        const Duration(seconds: 100),
        const Duration(seconds: 40),
      ),
      0,
    );
    expect(
      playbackBufferPercent(
        Duration.zero,
        Duration.zero,
        const Duration(seconds: 10),
      ),
      99,
    );
  });
  for (final keyboard in [0.0, 180.0]) {
    testWidgets('long sheet keeps close above keyboard $keyboard', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      tester.view.padding = FakeViewPadding(bottom: keyboard == 0 ? 34 : 0);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppBottomSheet<void>(
                  context: context,
                  scrollBody: true,
                  builder: (_) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 30; i++) Text('选项 $i'),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final close = find.byTooltip('关闭');
      expect(
        tester.getRect(close).bottom,
        lessThanOrEqualTo(390 - keyboard - 34),
      );
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -1000),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('保存')).bottom,
        lessThanOrEqualTo(390 - keyboard - 34),
      );
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.text('保存'), findsNothing);
    });
  }
}
