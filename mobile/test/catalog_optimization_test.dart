import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/widgets.dart';

class OptimizationApi extends ImageFindApi {
  OptimizationApi() : super(const FlutterSecureStorage());
  final pages = <Map<String, dynamic>>[];
  final searches = <String, Completer<List<SearchHit>>>{};
  final searchResults = <String, List<SearchHit>>{};
  int nextSearchId = 0;
  var imageUpload = Completer<String>();
  final imageIds = <String?>[];
  int imageUploads = 0;
  final uploadedCrops = <Uint8List>[];
  final updates = <String, Object?>{};
  final deleted = <String>[];
  bool offline = false, saveFails = false;
  String collectionName = 'Collection';
  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (path == 'search-tasks') {
      return [
        for (final id in searchResults.keys) {'id': id, 'status': 'completed'},
      ];
    }
    if (path == 'series')
      return [
        {'name': 'My series', 'video_count': 145},
      ];
    if (path == 'tag-groups')
      return [
        {
          'id': 'g',
          'name': 'Scenes',
          'tags': [
            {'id': 't', 'name': 'Beach', 'video_count': 145},
          ],
        },
      ];
    if (path == 'tags')
      return [
        {
          'id': 't',
          'name': 'Beach',
          'group_name': 'Scenes',
          'video_count': 145,
        },
      ];
    if (path != 'videos' && path != 'media') return [];
    pages.add({...?query});
    if (offline) throw const ApiException('offline');
    final start = query?['offset'] as int? ?? 0;
    final end = (start + (query?['limit'] as int? ?? 100)).clamp(0, 145);
    return [
      for (var i = start; i < end; i++)
        {'id': 'video-$i', 'title': 'video-$i', 'display_name': 'video-$i'},
    ];
  }

  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (path.startsWith('media-deletions/'))
      return {'status': 'completed', 'completed': 1, 'failed': 0, 'items': []};
    if (path.startsWith('search-tasks/')) {
      final id = path.split('/')[1];
      if (!path.endsWith('/results')) return {'label': 'Search'};
      return {
        'items': [
          for (final hit in searchResults[id]!)
            {
              'video_id': hit.video.id,
              'display_name': hit.video.title,
              'timestamp_ms': hit.positionMs,
            },
        ],
      };
    }
    if (path == 'videos/page' || path == 'media/page')
      throw const ApiException('legacy fixture', statusCode: 404);
    if (path == 'people/page') return {'items': [], 'next_cursor': null};
    if (path.startsWith('people/'))
      return {
        'id': path.split('/').last,
        'name':
            (updates[path] as Map?)?['name'] ??
            (path.endsWith('p-one') ? 'One' : 'Two'),
      };
    if (path.endsWith('/directory')) {
      pages.add({'directory': path, ...?query});
      return {
        'collection': {
          'id': 'c',
          'name': collectionName,
          'description': 'Description',
        },
        'breadcrumbs': [],
        'items': [],
        'next_cursor': null,
      };
    }
    if (path.startsWith('collections/')) {
      expect(query, {'summary_only': true, 'media_type': 'all'});
      return {
        'id': 'c',
        'name': collectionName,
        'description': 'Description',
        'video_count': 145,
      };
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> patchMap(String path, {Object? data}) async {
    if (saveFails) throw const ApiException('save failed');
    updates[path] = data;
    if (path.startsWith('collections/'))
      collectionName = (data as Map)['name'] as String;
    catalogMemory.invalidate();
    return {};
  }

  @override
  Future<void> delete(String path) async {
    deleted.add(path);
    catalogMemory.invalidate();
  }

  final cancellations = <Object?>[];
  @override
  void cancelSearch({Object? owner}) {
    cancellations.add(owner);
    super.cancelSearch(owner: owner);
  }

  final writes = <(String, Object?)>[];
  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    writes.add((path, data));
    if (path == 'media-deletions/preview')
      return {
        'revision': 'rev',
        'video_count': 0,
        'organization_count': 1,
        'protected_count': 0,
      };
    if (path == 'media-deletions') return {'job_id': 'delete-job'};
    if (saveFails) throw const ApiException('save failed');
    if (path == 'search-tasks') {
      final body = data as Map;
      final id = 'search-${nextSearchId++}';
      searchResults[id] = await search(
        body['text'] as String? ?? '',
        imageId: body['image_id'] as String?,
      );
      return {'id': id};
    }
    return {};
  }

  @override
  Future<List<SearchHit>> search(
    String text, {
    String? imageId,
    Object? owner,
  }) {
    imageIds.add(imageId);
    return (searches[text] = Completer<List<SearchHit>>()).future;
  }

  @override
  Future<String> uploadQueryImage(String path) {
    imageUploads++;
    return imageUpload.future;
  }

  @override
  Future<String> uploadQueryImagePng(Uint8List png) {
    uploadedCrops.add(png);
    return imageUpload.future;
  }
}

class PickImage extends ImagePickerPlatform {
  static String path = '';
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile(path);
}

Future<void> selectQueryImage(WidgetTester tester, {bool crop = false}) async {
  await tester.tap(find.byTooltip('以图搜图'));
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    await tester.tap(find.text('从照片中选择'));
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump(const Duration(milliseconds: 20));
      final button = crop
          ? find.widgetWithText(FilledButton, '使用裁剪图')
          : find.widgetWithText(OutlinedButton, '使用原图');
      if (button.evaluate().isNotEmpty &&
          tester.widget<ButtonStyleButton>(button).onPressed != null) {
        await tester.tap(button);
        if (!crop) return;
        for (var wait = 0; wait < 100; wait++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (find.text('裁剪搜索图片').evaluate().isEmpty) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Crop confirmation did not finish');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Image crop preview did not load');
  });
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> open(WidgetTester tester, OptimizationApi api, Widget page) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp(home: page),
    ),
  );
  await tester.pumpAndSettle();
}

List<SearchHit> hits(String name) => [
  SearchHit(
    video: VideoRecord.fromJson({'id': name, 'title': name}),
    positionMs: 0,
    evidence: name,
    kind: 'metadata',
  ),
];
Future<void> search(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
}

void main() {
  late Directory images;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    images = Directory.systemTemp.createTempSync('imagefind-search-');
    PickImage.path = '${images.path}/query.png';
    File(PickImage.path).writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAEAAAAAwCAIAAAAuKetIAAAAZElEQVR4nNXOQREAMAjAsK7+PTMRPLhGQd7QJnESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ESJ3ES53Vg6wP6dwFfI0o0xwAAAABJRU5ErkJggg==',
      ),
    );
  });
  tearDown(() => images.deleteSync(recursive: true));
  testWidgets('library loads beyond 100 and builds only visible cards', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(tester, api, const LibraryScreen());
    expect(api.pages.single['limit'], 24);
    for (var i = 0; i < 28; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
    }
    expect(api.pages.any((page) => (page['offset'] as int) >= 120), isTrue);
    expect(find.byType(MediaCard).evaluate().length, lessThan(24));
    expect(find.text('已显示全部'), findsOneWidget);
    final scrollable = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    final requests = api.pages.length;
    await tester.tap(find.text('系列'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('媒体'));
    await tester.pumpAndSettle();
    expect(api.pages.length, requests);
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      closeTo(offset, 1),
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('person pages have isolated filters and rename saves', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(
      tester,
      api,
      const PersonDetailScreen(
        id: 'p-one',
        initial: PersonRecord(id: 'p-one', name: 'One'),
      ),
    );
    expect(api.pages.first['person_id'], 'p-one');
    await tester.tap(find.byTooltip('管理人物'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '人物名称'), 'Renamed');
    await tester.tap(find.text('保存人物资料'));
    await tester.pumpAndSettle();
    expect(api.updates['people/p-one'], {'name': 'Renamed', 'hidden': false});
    expect(find.text('Renamed'), findsWidgets);
    await open(
      tester,
      api,
      const PersonDetailScreen(
        id: 'p-two',
        initial: PersonRecord(id: 'p-two', name: 'Two'),
      ),
    );
    expect(api.pages.last['person_id'], 'p-two');
    expect(find.text('Renamed'), findsNothing);
    expect(find.text('Two'), findsWidgets);
  });

  testWidgets('series and tag entries lead to filtered paged videos', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(tester, api, const LibraryScreen(initialTab: 'series'));
    await tester.tap(find.text('My series'));
    await tester.pumpAndSettle();
    expect(api.pages.last['series'], 'My series');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Beach'));
    await tester.pumpAndSettle();
    expect(api.pages.last['tag_ids'], 't');
  });

  testWidgets('collection summary stays small and edit errors allow retry', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(tester, api, const CollectionDetailScreen(id: 'c'));
    expect(
      api.pages.first,
      containsPair('directory', 'collections/c/directory'),
    );
    expect(api.pages.first['parent_id'], isNull);
    await tester.tap(find.byTooltip('合集操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑合集'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'New collection');
    api.saveFails = true;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('save failed'), findsOneWidget);
    api.saveFails = false;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.updates['collections/c'], {
      'name': 'New collection',
      'description': 'Description',
    });
    expect(find.text('New collection'), findsWidgets);
  });

  testWidgets(
    'deleting a collection requires confirmation and returns to library',
    (tester) async {
      final api = OptimizationApi();
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: TextButton(
                onPressed: () => context.push('/collection'),
                child: const Text('library'),
              ),
            ),
          ),
          GoRoute(
            path: '/collection',
            builder: (_, _) => const CollectionDetailScreen(id: 'c'),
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
      await tester.tap(find.text('library'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('合集操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('解散合集'));
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      expect(find.textContaining('默认保留视频'), findsOneWidget);
      await tester.tap(find.text('预览影响范围'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
      expect(api.deleted, isEmpty);
      expect(
        api.writes.where((r) => r.$1 == 'media-deletions').single.$2,
        containsPair('delete_videos', false),
      );
      expect(find.text('library'), findsOneWidget);
      expect(find.byType(CollectionDetailScreen), findsNothing);
    },
  );

  testWidgets('late search success or failure cannot overwrite newer search', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(tester, api, const SearchScreen());
    await search(tester, 'old');
    await search(tester, 'new');
    api.searches['new']!.complete(hits('new result'));
    await tester.pumpAndSettle();
    api.searches['old']!.completeError(const ApiException('old error'));
    await tester.pumpAndSettle();
    expect(find.textContaining('new result'), findsWidgets);
    expect(find.textContaining('old error'), findsNothing);
    await search(tester, 'third');
    await search(tester, 'fourth');
    api.searches['third']!.complete(hits('third result'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('new result'), findsWidgets);
    api.searches['fourth']!.complete(hits('fourth result'));
    await tester.pumpAndSettle();
    expect(find.textContaining('fourth result'), findsWidgets);
    expect(find.textContaining('third result'), findsNothing);
  });

  testWidgets('image search retries the uploaded image with original text', (
    tester,
  ) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = PickImage();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final api = OptimizationApi();
    await open(tester, api, const SearchScreen());
    await selectQueryImage(tester);
    api.imageUpload.complete('image-id');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    api.searches['']!.completeError(const ApiException('offline'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'unsent draft');
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(api.imageIds, ['image-id', 'image-id']);
    expect(api.imageUploads, 1);
    expect(api.searches.containsKey('unsent draft'), isFalse);
    api.searches['']!.complete(hits('image result'));
    await tester.pumpAndSettle();
    expect(find.textContaining('image result'), findsWidgets);
  });

  testWidgets('crop upload retries the same cropped PNG', (tester) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = PickImage();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final api = OptimizationApi();
    await open(tester, api, const SearchScreen());
    await selectQueryImage(tester, crop: true);
    expect(api.imageUploads, 0);
    final first = api.uploadedCrops.single;
    final header = ByteData.sublistView(first);
    expect(header.getUint32(16), 54);
    expect(header.getUint32(20), 42);
    api.imageUpload.completeError(const ApiException('offline'));
    await tester.pumpAndSettle();
    api.imageUpload = Completer<String>();
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(api.uploadedCrops, [first, first]);
    api.imageUpload.complete('cropped-id');
    await tester.pump();
    expect(api.imageIds, ['cropped-id']);
    api.searches['']!.complete(hits('cropped result'));
    await tester.pumpAndSettle();
  });

  testWidgets('restored flat search hit opens its video and timestamp', (
    tester,
  ) async {
    final api = OptimizationApi();
    api.searchResults['saved'] = [
      SearchHit(
        video: VideoRecord.fromJson({'id': 'clip-42', 'title': 'Hit result'}),
        positionMs: 409300,
        evidence: '',
        kind: 'image',
      ),
    ];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              const Scaffold(body: SearchScreen(taskId: 'saved')),
        ),
        GoRoute(
          path: '/player/:id',
          builder: (_, state) => Scaffold(body: Text(state.uri.toString())),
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
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hit result').first);
    await tester.pumpAndSettle();
    expect(find.text('/player/clip-42?t=409300'), findsOneWidget);
  });

  testWidgets('failed search keeps results and retries submitted text', (
    tester,
  ) async {
    final api = OptimizationApi();
    await open(tester, api, const SearchScreen());
    await search(tester, 'first');
    api.searches['first']!.complete(hits('retained result'));
    await tester.pumpAndSettle();
    await search(tester, 'second');
    api.searches['second']!.completeError(const ApiException('offline'));
    await tester.pumpAndSettle();
    expect(find.textContaining('retained result'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'draft');
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(api.searches.containsKey('draft'), isFalse);
    api.searches['second']!.complete(hits('recovered result'));
    await tester.pumpAndSettle();
    expect(find.textContaining('recovered result'), findsWidgets);
  });

  testWidgets(
    'failed image upload retries and missing images offer selection',
    (tester) async {
      final previous = ImagePickerPlatform.instance;
      ImagePickerPlatform.instance = PickImage();
      addTearDown(() => ImagePickerPlatform.instance = previous);
      final api = OptimizationApi();
      await open(tester, api, const SearchScreen());
      await selectQueryImage(tester);
      api.imageUpload.completeError(const ApiException('upload failed'));
      await tester.pumpAndSettle();
      api.imageUpload = Completer<String>();
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(api.imageUploads, 2);
      api.imageUpload.completeError(const ApiException('upload failed again'));
      await tester.pumpAndSettle();
      File(PickImage.path).deleteSync();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(api.imageUploads, 2);
      expect(find.text('请重新选择图片'), findsOneWidget);
      expect(find.text('选择图片'), findsOneWidget);
    },
  );

  testWidgets('search recovery fits small screens with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = OptimizationApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: const SearchScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await search(tester, 'test');
    api.searches['test']!.completeError(const ApiException('offline'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an old image upload cannot start a search after new text', (
    tester,
  ) async {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = PickImage();
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final api = OptimizationApi();
    await open(tester, api, const SearchScreen());
    await selectQueryImage(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await search(tester, 'text');
    api.imageUpload.complete('image');
    await tester.pump();
    expect(api.searches.keys, ['text']);
    api.searches['text']!.complete(hits('text result'));
    await tester.pumpAndSettle();
    expect(find.textContaining('text result'), findsWidgets);
  });
  testWidgets(
    'library more sorts and batches loaded pages with failure retry',
    (tester) async {
      final api = OptimizationApi();
      await open(tester, api, const LibraryScreen());
      await tester.tap(find.byTooltip('资料库菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('最近加入'));
      await tester.pumpAndSettle();
      expect(api.pages.last['sort'], 'added');
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1800));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1800));
      await tester.pumpAndSettle();
      final loaded = api.pages.where((p) => p['sort'] == 'added').length * 24;
      expect(loaded, lessThan(145));
      await tester.tap(find.byTooltip('资料库菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('批量整理'));
      await tester.pumpAndSettle();
      final scroll = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      scroll.controller!.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('选择已加载视频'));
      await tester.tap(find.text('选择已加载视频'));
      await tester.pumpAndSettle();
      expect(find.text('已选 $loaded / 500'), findsOneWidget);
      api.saveFails = true;
      await tester.tap(find.text('整理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加分类标签'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scenes / Beach'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('已选 $loaded / 500'), findsOneWidget);
      expect((api.writes.last.$2 as Map)['video_ids'].length, loaded);
      api.saveFails = false;
      await tester.tap(find.text('整理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('替换分类标签'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scenes / Beach'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('替换分类标签？'), findsOneWidget);
      await tester.tap(find.text('替换'));
      await tester.pumpAndSettle();
      expect((api.writes.last.$2 as Map)['action'], 'replace');
      expect(find.text('清空选择'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('hiding the retained search branch preserves its task', (
    tester,
  ) async {
    final api = OptimizationApi();
    bool visible = true;
    late StateSetter toggle;
    await open(
      tester,
      api,
      StatefulBuilder(
        builder: (context, update) {
          toggle = update;
          return TickerMode(enabled: visible, child: const SearchScreen());
        },
      ),
    );
    await search(tester, 'pending');
    toggle(() => visible = false);
    await tester.pump();
    expect(api.cancellations, isEmpty);
    api.searches['pending']!.complete(hits('late result'));
    await tester.pump();
    toggle(() => visible = true);
    await tester.pumpAndSettle();
    expect(find.textContaining('late result'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
