import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/duplicate_suggestions.dart';
import 'package:imagefind_mobile/src/state.dart';

class DuplicateApi extends ImageFindApi {
  DuplicateApi() : super(const FlutterSecureStorage());
  int analyze = 0, dismiss = 0, deleted = 0;
  bool run = false;
  Map<String, dynamic> record(String id) => {
    'id': id,
    'title': '测试视频 $id',
    'fingerprint': 'fp-$id',
    'duration_ms': 180000,
    'size_bytes': 300000000,
    'width': 1920,
    'height': 1080,
    'source_name': '测试来源',
  };
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (path != 'duplicate-suggestions') return {};
    return {
      'items': run
          ? [
              {
                'id': 'one',
                'kind': 'overlap',
                'stale': false,
                'left': record('a'),
                'right': record('b'),
                'evidence': {
                  'left_start_ms': 30000,
                  'left_end_ms': 90000,
                  'right_start_ms': 1000,
                  'right_end_ms': 61000,
                  'matched_frames': 7,
                },
              },
            ]
          : [],
      'next_cursor': null,
      'run': run
          ? {
              'id': 'job',
              'status': 'completed',
              'message': '检查完成',
              'stats': {'indexed_videos': 2, 'total_videos': 3},
            }
          : null,
    };
  }

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    if (path.endsWith('/analyze')) {
      analyze++;
      run = true;
      return {'job_id': 'job'};
    }
    if (path.endsWith('/dismiss')) {
      dismiss++;
      return {'status': 'ignored'};
    }
    return {};
  }

  @override
  Future<void> delete(String path) async {
    deleted++;
  }
}

void main() {
  testWidgets(
    'checking is manual and overlapping content requires an explicit delete decision',
    (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = DuplicateApi();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: const MaterialApp(home: DuplicateSuggestionsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.analyze, 0);
      expect(api.deleted, 0);
      await tester.tap(find.text('检查重复内容'));
      await tester.pumpAndSettle();
      expect(api.analyze, 1);
      expect(find.text('部分片段重叠'), findsOneWidget);
      expect(find.text('匹配片段 0:30–1:30 · 7 个画面'), findsOneWidget);
      await tester.ensureVisible(find.text('移入回收站').first);
      await tester.tap(find.text('移入回收站').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('删除会移走整个视频'), findsOneWidget);
      expect(api.deleted, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.deleted, 0);
      await tester.ensureVisible(find.text('忽略此建议'));
      await tester.tap(find.text('忽略此建议'));
      await tester.pumpAndSettle();
      expect(api.dismiss, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
