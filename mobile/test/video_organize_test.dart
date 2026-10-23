import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/video_organize.dart';

class OrganizeApi extends ImageFindApi {
  OrganizeApi() : super(const FlutterSecureStorage());
  bool fail = false;
  final writes = <(String, Object?)>[];
  @override
  Future<List<Map<String, dynamic>>> catalogList(
    String path, {
    Map<String, dynamic>? query,
    bool force = false,
  }) async => path == 'collections'
      ? [
          {'id': 'c', 'name': '合集 A'},
        ]
      : [
          {
            'id': 'g',
            'name': '类型',
            'selection_mode': 'single',
            'tags': [
              {'id': 't1', 'name': '旅行'},
              {'id': 't2', 'name': '生活'},
            ],
          },
        ];
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async => {
    'collection_id': 'c',
    'tag_items': [
      {'id': 't1'},
    ],
  };
  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    if (fail) throw const ApiException('暂时离线');
    writes.add((path, data));
    return {'ok': true};
  }
}

void main() {
  for (final collection in [false, true])
    testWidgets(
      'organize ${collection ? 'collection' : 'tags'} preserves choice on failure and saves additive intent',
      (tester) async {
        final api = OrganizeApi();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => organizeVideo(
                    context,
                    api,
                    const VideoRecord(id: 'v', title: '视频', durationMs: 0),
                    collection: collection,
                  ),
                  child: const Text('整理'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('整理'));
        await tester.pumpAndSettle();
        if (collection) {
          await tester.tap(find.text('合集 A'));
          await tester.pump();
        } else {
          await tester.tap(find.text('旅行'));
          await tester.pump();
          await tester.tap(find.text('生活'));
          await tester.pump();
          final choices = tester
              .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
              .toList();
          expect(choices.map((c) => c.value), [false, true]);
        }
        api.fail = true;
        await tester.tap(find.text('加入所选'));
        await tester.pumpAndSettle();
        expect(find.textContaining('已保留选择'), findsOneWidget);
        api.fail = false;
        await tester.tap(find.text('加入所选'));
        await tester.pumpAndSettle();
        expect(
          api.writes.single.$1,
          collection ? 'collections/c/videos' : 'videos/tags/bulk',
        );
        expect(
          api.writes.single.$2,
          collection
              ? {
                  'video_ids': ['v'],
                  'append': true,
                }
              : {
                  'video_ids': ['v'],
                  'tag_ids': ['t2'],
                  'action': 'add',
                },
        );
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
}
