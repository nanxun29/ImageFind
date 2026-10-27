import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/transfer_awake.dart';
import 'package:imagefind_mobile/src/widgets.dart';

void main() {
  testWidgets('awake setting uses the shared tile and persists across visits', (
    tester,
  ) async {
    const channel = MethodChannel('imagefind/transfer_awake');
    var enabled = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'get') return enabled;
      if (call.method == 'set') enabled = call.arguments as bool;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    Widget screen(int key) => MaterialApp(
      home: Scaffold(body: TransferAwakeTile(key: ValueKey(key))),
    );
    await tester.pumpWidget(screen(1));
    await tester.pumpAndSettle();
    expect(find.byType(AppListTile), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(enabled, isTrue);
    await tester.pumpWidget(screen(2));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });
}
