import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/state.dart';

class TagsApi extends ImageFindApi {
  TagsApi() : super(const FlutterSecureStorage());
  @override
  Future<List<Map<String, dynamic>>> catalogList(
    String path, {
    Map<String, dynamic>? query,
    bool force = false,
  }) async => [
    {'id': 'travel', 'name': '旅行', 'group_name': '未分组', 'video_count': 1},
  ];
  @override
  Future<CatalogPage<VideoRecord>> videosPage({
    String? cursor,
    Map<String, dynamic> query = const {},
  }) async => const CatalogPage([], null);
}

void main() {
  testWidgets(
    'category browsing opens tag videos directly with examples in its category menu',
    (tester) async {
      final api = TagsApi();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: TagBrowseList())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('旅行'), findsOneWidget);
      expect(find.text('未分组'), findsNothing);
      expect(find.text('AI 分类设置'), findsNothing);
      await tester.tap(find.byTooltip('分类菜单'));
      await tester.pumpAndSettle();
      expect(find.text('添加示例视频'), findsOneWidget);
      await tester.tapAt(const Offset(10, 200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('旅行'));
      await tester.pumpAndSettle();
      expect(find.text('AI 分类设置'), findsNothing);
      expect(find.text('还没有视频'), findsOneWidget);
    },
  );
}
