import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/media_readiness.dart';
import 'package:imagefind_mobile/src/state.dart';

class ReadinessApi extends ImageFindApi {
  ReadinessApi() : super(const FlutterSecureStorage());
  int reads = 0;
  bool fail = false;
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    reads++;
    if (fail && reads == 1) throw const ApiException('暂时离线');
    return {
      'id': 'v',
      'available': true,
      'index_state': {
        'visual': 'pending',
        'ocr': 'ready',
        'faces': 'unavailable',
      },
    };
  }
}

void main() {
  testWidgets(
    'playback and AI readiness stay separate and expose task recovery',
    (tester) async {
      final api = ReadinessApi();
      var tasks = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: MaterialApp(
            home: Scaffold(
              body: MediaReadiness(videoId: 'v', onTasks: () => tasks++),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('播放入口：可用'), findsOneWidget);
      expect(find.textContaining('AI 画面检索：待处理'), findsOneWidget);
      expect(find.textContaining('画面文字检索：已就绪'), findsOneWidget);
      await tester.tap(find.text('查看处理任务'));
      expect(tasks, 1);
      expect(api.reads, 1);
    },
  );
  testWidgets('failed state lookup can retry without changing transfer state', (
    tester,
  ) async {
    final api = ReadinessApi()..fail = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(body: MediaReadiness(videoId: 'v')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂时无法确认媒体状态'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('媒体处理状态'), findsOneWidget);
    expect(api.reads, 2);
  });
  testWidgets('missing association remains unknown', (tester) async {
    final api = ReadinessApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(body: MediaReadiness(videoId: null)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('媒体关联正在确认'), findsOneWidget);
    expect(api.reads, 0);
  });
}
