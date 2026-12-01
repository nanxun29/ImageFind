import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/workbench_screens.dart';
import 'package:imagefind_mobile/src/state.dart';

class StatusApi extends ImageFindApi {
  StatusApi(this.responses) : super(const FlutterSecureStorage());
  final Map<String, dynamic> responses;
  @override
  Future<dynamic> getDynamic(
    String path, {
    Map<String, dynamic>? query,
  }) async => responses[path];
}

Future<void> open(
  WidgetTester tester,
  String section,
  Map<String, dynamic> responses,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiProvider.overrideWithValue(StatusApi(responses))],
      child: MaterialApp(home: ManagementSectionScreen(section: section)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('resources bind nested GPU and derive actual memory usage', (
    tester,
  ) async {
    await open(tester, 'resources', {
      'system/resources': {
        'cpu_percent': 12,
        'memory_total_bytes': 1000,
        'memory_available_bytes': 250,
        'gpu': {'utilization_percent': 37},
      },
    });
    expect(find.text('12%'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(find.text('37%'), findsOneWidget);
    expect(find.textContaining('utilization_percent'), findsNothing);
  });
  testWidgets('model status object renders known components', (tester) async {
    await open(tester, 'models', {
      'models': {
        'operational_components': {
          'visual': true,
          'ocr': false,
          'faces': false,
        },
        'component_versions': {'visual': 'v2'},
      },
    });
    expect(find.text('画面语义'), findsOneWidget);
    expect(find.text('v2'), findsOneWidget);
    expect(find.text('可用'), findsOneWidget);
    expect(find.text('未就绪'), findsNWidgets(2));
    expect(find.byType(ExpansionTile), findsOneWidget);
  });
  testWidgets('empty backups do not claim healthy completed backup', (
    tester,
  ) async {
    await open(tester, 'backups', {
      'backups/status': {'can_restore': false},
      'backups': [],
    });
    expect(find.text('尚无备份'), findsOneWidget);
    expect(find.text('恢复需使用空实例'), findsOneWidget);
    expect(find.text('备份状态良好'), findsNothing);
  });
}
