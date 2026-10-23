import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/widgets.dart';

class CatalogApi extends ImageFindApi {
  CatalogApi() : super(const FlutterSecureStorage());
  int calls = 0;
  bool offline = false;
  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    calls++;
    if (offline) throw const ApiException('offline');
    return [
      {'name': '$path-$calls'},
    ];
  }
}

void main() {
  testWidgets('hidden catalog waits until visible to revalidate', (
    tester,
  ) async {
    final api = CatalogApi();
    Widget page(bool visible) => MaterialApp(
      home: Scaffold(
        body: TickerMode(
          enabled: visible,
          child: CatalogListPane<List<Map<String, dynamic>>>(
            api: api,
            path: 'series',
            load: (force) => api.catalogList('series', force: force),
            data: (rows) => ListView(
              children: rows.map((row) => Text('${row['name']}')).toList(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    api.catalogMemory.invalidate();
    await tester.pumpAndSettle();
    expect(api.calls, 1);
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(api.calls, 2);
    expect(find.text('series-2'), findsOneWidget);
  });
  testWidgets('failed background refresh keeps list and retry replaces it', (
    tester,
  ) async {
    final api = CatalogApi();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CatalogListPane<List<Map<String, dynamic>>>(
            api: api,
            path: 'series',
            load: (force) => api.catalogList('series', force: force),
            data: (rows) => ListView(
              children: rows.map((row) => Text('${row['name']}')).toList(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    api.offline = true;
    api.catalogMemory.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('series-1'), findsOneWidget);
    expect(find.text('更新失败，已保留当前内容'), findsOneWidget);
    expect(api.calls, 2);
    await tester.pump(const Duration(seconds: 10));
    expect(api.calls, 2);
    // A forced retry may fail too: previous rows must remain visible.
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('series-1'), findsOneWidget);
    expect(api.calls, 3);
    api.offline = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('series-4'), findsOneWidget);
  });
  testWidgets(
    'initial error is not retried automatically and session clear removes previous data',
    (tester) async {
      final api = CatalogApi()..offline = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CatalogListPane<List<Map<String, dynamic>>>(
              api: api,
              path: 'series',
              load: (force) => api.catalogList('series', force: force),
              data: (rows) => ListView(
                children: rows.map((row) => Text('${row['name']}')).toList(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, 1);
      expect(find.text('暂时无法载入'), findsOneWidget);
      api.offline = false;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('series-2'), findsOneWidget);
      api.catalogMemory.clear();
      await tester.pumpAndSettle();
      expect(find.text('series-2'), findsNothing);
    },
  );
}
