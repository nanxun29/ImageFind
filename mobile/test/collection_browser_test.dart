import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/collection_browser.dart';
import 'package:imagefind_mobile/src/screens/collection_cover.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/theme.dart';

class DirectoryApi extends ImageFindApi {
  DirectoryApi() : super(const FlutterSecureStorage());
  final requests = <(String, Map<String, dynamic>)>[];
  final writes = <(String, Object?)>[];
  String? openedParent;
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    requests.add((path, {...?query}));
    if (path.endsWith('cover/pending')) return {};
    if (path.endsWith('cover/candidates'))
      return {'items': [], 'next_cursor': null};
    final parent = query?['parent_id'];
    final items = parent == null
        ? [
            {
              'id': 'g',
              'kind': 'group',
              'name': '2026 年旅行与家人朋友的合影',
              'video_count': 1200,
            },
            {'id': 'empty', 'kind': 'group', 'name': '空目录', 'video_count': 0},
          ]
        : parent == 'g'
        ? [
            {'id': 'h', 'kind': 'group', 'name': '海边', 'video_count': 2},
          ]
        : parent == 'h'
        ? [
            for (var i = 0; i < 2; i++)
              {
                'id': 'i$i',
                'kind': 'video',
                'video_id': 'v$i',
                'name': '照片$i',
                'media_type': 'image',
                'video': {'id': 'v$i', 'title': '照片$i', 'media_type': 'image'},
              },
          ]
        : [];
    return {
      'collection': {'id': 'c', 'name': '家庭影像合集', 'description': '记录旅行和日常'},
      'breadcrumbs': [
        if (parent == 'g' || parent == 'h') {'id': 'g', 'name': '2026 年旅行'},
        if (parent == 'h') {'id': 'h', 'name': '海边'},
      ],
      'items': items,
      'next_cursor': null,
    };
  }

  @override
  Future<List<CollectionRecord>> collections({bool force = false}) async => [
    const CollectionRecord(id: 'c', name: '家庭影像合集'),
  ];
  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    writes.add((path, data));
    return {};
  }
}

Future<GoRouter> openBrowser(
  WidgetTester tester,
  DirectoryApi api, {
  String location = '/collection/c',
}) async {
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: '/collection/:id',
        builder: (_, state) => CollectionBrowserScreen(
          id: state.pathParameters['id']!,
          parentId: state.uri.queryParameters['parent'],
        ),
      ),
      GoRoute(
        path: '/player/:id',
        builder: (_, state) {
          api.openedParent = state.uri.queryParameters['parent'];
          final entry = state.extra! as PlaybackListEntry;
          return Scaffold(
            appBar: AppBar(),
            body: Text('当前层队列 ${entry.videos.length}'),
          );
        },
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  var hasCjkFont = false;
  setUpAll(() async {
    final fontPath =
        Platform.environment['IMAGEFIND_TEST_CJK_FONT'] ??
        '${Platform.environment['SystemRoot'] ?? '/nonexistent'}/Fonts/msyh.ttc';
    final font = File(fontPath);
    if (await font.exists()) {
      await (FontLoader(
        'CollectionTestCJK',
      )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
      hasCjkFont = true;
    }
    var directory = File(Platform.resolvedExecutable).parent;
    for (var i = 0; i < 7; i++) {
      final icons = File(
        '${directory.path}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      );
      if (await icons.exists()) {
        await (FontLoader(
          'MaterialIcons',
        )..addFont(icons.readAsBytes().then(ByteData.sublistView))).load();
        break;
      }
      directory = directory.parent;
    }
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets(
    'drills into groups, preserves level queue and saves sort only locally',
    (tester) async {
      final api = DirectoryApi();
      final router = await openBrowser(tester, api);
      addTearDown(router.dispose);
      expect(find.text('海边'), findsNothing);
      await tester.tap(find.text('2026 年旅行与家人朋友的合影'));
      await tester.pumpAndSettle();
      expect(api.requests.last.$2['parent_id'], 'g');
      await tester.tap(find.byTooltip('设置本层排序'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is CheckedPopupMenuItem<String> && widget.value == 'name',
        ),
      );
      await tester.pumpAndSettle();
      expect(api.writes, isEmpty);
      expect(api.requests.last.$2['sort'], 'name');
      await tester.tap(find.text('海边'));
      await tester.pumpAndSettle();
      expect(api.requests.last.$2['parent_id'], 'h');
      expect(api.requests.last.$2['sort'], 'name');
      await tester.tap(find.text('照片0'));
      await tester.pumpAndSettle();
      expect(api.openedParent, 'h');
      expect(find.text('当前层队列 2'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('设置本层封面'));
      await tester.pumpAndSettle();
      expect(find.byType(CollectionCoverScreen), findsOneWidget);
      expect(
        api.requests
            .where((r) => r.$1.endsWith('/cover/candidates'))
            .last
            .$2['group_id'],
        'h',
      );
      expect(find.text('暂无人物画面'), findsOneWidget);
      expect(find.text('暂无人物画面，可上传图片设置封面。'), findsNothing);
    },
  );

  testWidgets('moving a group excludes itself from destinations', (
    tester,
  ) async {
    final api = DirectoryApi();
    final router = await openBrowser(tester, api);
    addTearDown(router.dispose);
    await tester.tap(find.byTooltip('操作 2026 年旅行与家人朋友的合影'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移动到…'));
    await tester.pumpAndSettle();
    expect(find.byType(CollectionDestinationScreen), findsOneWidget);
    expect(find.text('2026 年旅行与家人朋友的合影'), findsNothing);
    expect(find.text('空目录'), findsOneWidget);
    await tester.tap(find.text('空目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移动到当前层级'));
    await tester.pumpAndSettle();
    expect((api.writes.single.$2 as Map)['target_parent_id'], 'empty');
  });

  testWidgets('changing a deep link updates the existing directory screen', (
    tester,
  ) async {
    final api = DirectoryApi();
    final router = await openBrowser(tester, api);
    addTearDown(router.dispose);
    router.go('/collection/c?parent=h');
    await tester.pumpAndSettle();
    expect(api.requests.last.$2['parent_id'], 'h');
    expect(find.text('照片0'), findsOneWidget);
    router.go('/collection/c?parent=empty');
    await tester.pumpAndSettle();
    expect(find.text('照片0'), findsNothing);
    expect(find.text('当前层级为空'), findsOneWidget);
    expect(find.text('当前层级为空，可新建分组或添加媒体。'), findsNothing);
  });

  testWidgets(
    'collection grid supports narrow, wide, dark and large text layouts',
    (tester) async {
      final boundaryKey = GlobalKey();
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());
      tester.view.devicePixelRatio = 1;
      for (final width in [320.0, 390.0, 840.0]) {
        for (final brightness in [Brightness.light, Brightness.dark]) {
          tester.view.physicalSize = Size(width, 900);
          final api = DirectoryApi();
          await tester.pumpWidget(
            ProviderScope(
              overrides: [apiProvider.overrideWithValue(api)],
              child: MaterialApp(
                theme: buildTheme(brightness, TargetPlatform.android).copyWith(
                  textTheme: buildTheme(brightness, TargetPlatform.android)
                      .textTheme
                      .apply(
                        fontFamily: hasCjkFont ? 'CollectionTestCJK' : null,
                      ),
                ),
                builder: (_, child) => MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 900),
                    textScaler: const TextScaler.linear(1.6),
                  ),
                  child: child!,
                ),
                home: RepaintBoundary(
                  key: boundaryKey,
                  child: CollectionBrowserScreen(
                    key: ValueKey('$width$brightness'),
                    id: 'c',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$width $brightness');
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final directory = Directory('../.artifacts/collections');
            await directory.create(recursive: true);
            await File(
              '${directory.path}/${width.toInt()}-${brightness.name}.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }
      }
    },
  );
}
