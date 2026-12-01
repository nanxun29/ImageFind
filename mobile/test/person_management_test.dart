import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/person_management.dart';

class PersonApi extends ImageFindApi {
  PersonApi() : super(const FlutterSecureStorage());
  bool fail = true, unsupported = false;
  String returnedId = 'keeper';
  final writes = <Object?>[];
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (unsupported) throw const ApiException('接口不存在');
    if (path == 'people/page')
      return {
        'items': [
          {'id': 'other', 'name': '重复人物', 'face_count': 2},
        ],
        'next_cursor': null,
      };
    return {
      'id': path.split('/').last,
      'name': path.endsWith('other') ? '重复人物' : '保留人物',
      'hidden': 0,
    };
  }

  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async => [];
  @override
  Future<CatalogPage<VideoRecord>> videosPage({
    String? cursor,
    Map<String, dynamic> query = const {},
  }) async => const CatalogPage([], null);
  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    writes.add(data);
    if (fail) throw const ApiException('暂时无法合并');
    return {'id': returnedId, 'ok': true};
  }
}

void main() {
  testWidgets(
    'merged detail replaces the source route and back returns to the list',
    (tester) async {
      final api = PersonApi()
        ..fail = false
        ..returnedId = 'other';
      final router = GoRouter(
        initialLocation: '/library',
        routes: [
          GoRoute(
            path: '/library',
            builder: (_, _) => const Scaffold(body: Text('人物列表')),
          ),
          GoRoute(
            path: '/person/:id',
            builder: (_, state) =>
                PersonDetailScreen(id: state.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      router.push('/person/keeper');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, '管理人物'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('合并重复人物'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重复人物'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('合并人物'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重复人物').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('合并人物'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.last.matchedLocation,
        '/person/other',
      );
      expect(find.text('重复人物'), findsWidgets);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('人物列表'), findsOneWidget);
    },
  );
  testWidgets(
    'merge confirms identity, preserves selection on failure and returns target',
    (tester) async {
      final api = PersonApi();
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => PersonManagementScreen(
                        api: api,
                        personId: 'keeper',
                        name: '保留人物',
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('合并重复人物'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重复人物'));
      await tester.pumpAndSettle();
      Future<void> submit() async {
        await tester.scrollUntilVisible(
          find.text('合并人物'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('合并人物'));
        await tester.tap(find.text('合并人物'));
        await tester.pumpAndSettle();
        expect(find.textContaining('并记住本次纠正'), findsOneWidget);
        await tester.tap(find.text('确认'));
        await tester.pumpAndSettle();
      }

      await submit();
      expect(api.writes.length, 1);
      expect(result, isNull);
      expect(api.writes.single, {
        'source_ids': ['other'],
      });
      api.fail = false;
      await submit();
      expect(api.writes.length, 2);
      expect(result, 'keeper');
    },
  );
  testWidgets('unsupported server cannot submit defaults', (tester) async {
    final api = PersonApi()..unsupported = true;
    await tester.pumpWidget(
      MaterialApp(
        home: PersonManagementScreen(
          api: api,
          personId: 'keeper',
          name: '保留人物',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('检查连接'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '保存人物资料'),
    );
    expect(button.onPressed, isNull);
    expect(api.writes, isEmpty);
  });
}
