import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/tag_ai.dart';

class TagApi extends ImageFindApi {
  TagApi() : super(const FlutterSecureStorage());
  bool fail = true, failLoad = false;
  Object? savedFrames;
  final writes = <String>[];
  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (failLoad) throw const ApiException('加载失败');
    if (path == 'tags')
      return [
        {
          'id': 'tag',
          'name': 'Example',
          'ai_enabled': true,
          'ai_method': 'examples',
          'example_threshold': .75,
        },
      ];
    if (path.endsWith('/examples'))
      return [
        {'frame_id': 'f', 'video_id': 'v', 'timestamp_ms': 1000, 'valid': true},
      ];
    return [];
  }

  @override
  Future<Map<String, dynamic>> patchMap(String path, {Object? data}) async {
    writes.add(path);
    if (fail) throw const ApiException('暂时无法保存');
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> putMap(String path, {Object? data}) async {
    savedFrames = data;
    writes.add(path);
    return {'ok': true};
  }
}

Widget host(TagApi api) => ProviderScope(
  overrides: [maskCoversProvider.overrideWith((ref) async => false)],
  child: MaterialApp(
    home: TagAiScreen(api: api, tag: const {'id': 'tag', 'name': 'Example'}),
  ),
);

void main() {
  testWidgets('example configuration keeps references after save failure', (
    tester,
  ) async {
    final api = TagApi();
    await tester.pumpWidget(host(api));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('保存配置'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('保存配置'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法保存'), findsWidgets);
    api.fail = false;
    await tester.ensureVisible(find.text('保存配置'));
    await tester.tap(find.text('保存配置'));
    await tester.pumpAndSettle();
    expect(api.savedFrames, {
      'frame_ids': ['f'],
    });
    expect(find.text('配置已保存'), findsOneWidget);
    expect(api.writes.any((p) => p.contains('/decide')), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('failed config loading cannot overwrite existing settings', (
    tester,
  ) async {
    final api = TagApi()..failLoad = true;
    await tester.pumpWidget(host(api));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('保存配置'), findsNothing);
    expect(api.writes, isEmpty);
    api.failLoad = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('启用 AI 建议'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
