import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/transfer_awake.dart';

void main() {
  testWidgets('keep-awake defaults off and saves the selection', (
    tester,
  ) async {
    var saved = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('imagefind/transfer_awake'),
          (call) async {
            if (call.method == 'get') return saved;
            if (call.method == 'set') saved = call.arguments == true;
            return null;
          },
        );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TransferAwakeTile())),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      false,
    );
    await tester.tap(find.text('传输时保持屏幕常亮'));
    await tester.pumpAndSettle();
    expect(saved, true);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
