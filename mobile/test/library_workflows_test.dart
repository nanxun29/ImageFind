import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/playback_information.dart';
import 'package:imagefind_mobile/src/screens/video_picker.dart';

class LibraryApi extends ImageFindApi {
  LibraryApi() : super(const FlutterSecureStorage());
  final queries = <Map<String, dynamic>>[];
  final writes = <Map<String, dynamic>>[];
  bool fail = true;
  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    expect(path, 'collections/c/unassigned-videos');
    queries.add(query!);
    final offset = query['offset'] as int;
    return List.generate(
      offset == 0 ? 24 : 1,
      (i) => {
        'id': 'v${offset + i}',
        'title': 'video ${offset + i}',
        'duration_ms': 1000,
      },
    );
  }

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    expect(path, 'collections/c/videos');
    writes.add(Map<String, dynamic>.from(data as Map));
    if (fail) throw const ApiException('部分视频已加入合集，请调整选择');
    return {'updated': (data['video_ids'] as List).length};
  }
}

Widget testApp({required Widget home}) => ProviderScope(
  overrides: [maskCoversProvider.overrideWith((ref) async => false)],
  child: MaterialApp(home: home),
);

void main() {
  testWidgets(
    'picker stays above keyboard and preserves selection across rotation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(
        testApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    addUnassignedVideos(context, LibraryApi(), 'c'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('video 0'));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(find.text('确定（1）')).dy, lessThan(544));
      tester.view.physicalSize = const Size(844, 390);
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      await tester.pumpAndSettle();
      expect(find.text('确定（1）'), findsOneWidget);
      expect(tester.getBottomRight(find.text('确定（1）')).dy, lessThan(210));
      expect(find.byTooltip('关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
    },
  );
  testWidgets('information close remains visible while its contents scroll', (
    tester,
  ) async {
    var closed = false;
    await tester.pumpWidget(
      testApp(
        home: Scaffold(
          body: SizedBox(
            width: 280,
            height: 180,
            child: PlaybackInformation(
              read: () => {for (var i = 0; i < 20; i++) '信息 $i': '长地址内容' * 20},
              onPicture: () {},
              onRecovery: () {},
              onClose: () => closed = true,
            ),
          ),
        ),
      ),
    );
    final before = tester.getRect(find.byTooltip('关闭'));
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byTooltip('关闭')), before);
    await tester.tap(find.byTooltip('关闭'));
    expect(closed, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('collection selection survives paging and rejected submission', (
    tester,
  ) async {
    final api = LibraryApi();
    await tester.pumpWidget(
      testApp(
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => addUnassignedVideos(c, api, 'c'),
              child: const Text('add'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('video 0'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('加载更多'),
      400,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('video 24'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('video 24'));
    await tester.pump();
    await tester.tap(find.text('确定（2）'));
    await tester.pumpAndSettle();
    expect(find.textContaining('部分视频已加入合集'), findsOneWidget);
    expect(find.text('确定（2）'), findsOneWidget);
    expect(api.writes.single['video_ids'], ['v0', 'v24']);
    expect(api.writes.single['unassigned_only'], isTrue);
    api.fail = false;
    await tester.tap(find.text('确定（2）'));
    await tester.pumpAndSettle();
    expect(find.text('已添加 2 部视频'), findsOneWidget);
    expect(api.queries.last['offset'], 24);
  });
  testWidgets(
    'information updates only while sheet is mounted and wraps addresses',
    (tester) async {
      var mode = '直链';
      await tester.pumpWidget(
        testApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: PlaybackInformation(
                read: () => {
                  '播放方式': mode,
                  '直链地址': 'https://example.test/${'long-' * 30}',
                },
                onClose: () {},
                onPicture: () {},
                onRecovery: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('直链'), findsOneWidget);
      mode = '中转';
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('中转'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('new video metadata remains optional and survives serialization', () {
    final old = VideoRecord.fromJson({'id': 'old', 'title': 'old'});
    expect(old.videoBitrate, 0);
    final video = VideoRecord.fromJson({
      'id': 'new',
      'title': 'new',
      'video_bitrate_bps': 5000000,
      'container_bitrate_bps': 5200000,
      'size_bytes': 99,
      'codec': 'hevc',
    });
    final copy = VideoRecord.fromJson(video.copyWith(favorited: true).toJson());
    expect(copy.videoBitrate, 5000000);
    expect(copy.codec, 'hevc');
    expect(copy.sizeBytes, 99);
    expect(formatBitrate(5000000), '5.00 Mbps');
  });
}
