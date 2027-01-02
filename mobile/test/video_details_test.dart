import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/offline_actions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/video_editor.dart';
import 'package:imagefind_mobile/src/screens/video_cover.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/video_metadata.dart';
import 'package:imagefind_mobile/src/widgets.dart';

class DetailsApi extends ImageFindApi {
  DetailsApi() : super(const FlutterSecureStorage());
  final updates = <Map<String, dynamic>>[];
  bool failSave = false,
      failDelete = false,
      failPoll = false,
      failAssign = false;
  String jobStatus = 'running';
  int previews = 0, submissions = 0, polls = 0;
  final deleted = <String>[];
  final deletionOptions = <Map>[];
  final assignments = <String?>[];
  final raw = <String, dynamic>{
    'id': 'video',
    'metadata_patch_mode': 'partial',
    'display_name': 'file.mp4',
    'metadata': {
      'title': 'old title',
      'series': 'old series',
      'description': 'keep description',
      'studio': 'keep studio',
    },
    'actors': ['Person'],
    'tag_items': [
      {'id': 't1'},
      {'id': 't3'},
    ],
  };
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (path.startsWith('media-deletions/'))
      return {'status': 'completed', 'completed': 1, 'failed': 0, 'items': []};
    if (path.startsWith('jobs/')) {
      polls++;
      if (failPoll) throw const ApiException('offline');
      return {'status': jobStatus, 'error': 'extract failed'};
    }
    if (path.startsWith('collections/'))
      return {
        'items': [
          {
            'id': 'g1',
            'kind': 'group',
            'name': 'Group',
            'children': [
              {'id': 'g2', 'kind': 'group', 'name': 'Nested', 'children': []},
            ],
          },
        ],
      };
    return raw;
  }

  @override
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async => [
    {
      'id': 'g',
      'name': 'Type',
      'selection_mode': 'single',
      'tags': [
        {'id': 't1', 'name': 'One'},
        {'id': 't2', 'name': 'Two'},
      ],
    },
    {
      'id': 'm',
      'name': 'Other',
      'selection_mode': 'multi',
      'tags': [
        {'id': 't3', 'name': 'Three'},
      ],
    },
  ];
  @override
  Future<List<CollectionRecord>> collections({bool force = false}) async => [
    const CollectionRecord(id: 'c1', name: 'Existing series'),
  ];
  @override
  Future<void> updateVideoMetadata(
    String videoId,
    Map<String, dynamic> changes,
  ) async {
    updates.add(changes);
    if (failSave) throw const ApiException('save failed');
  }

  @override
  Future<void> assignVideoCollection(
    String videoId,
    String collectionId, {
    String? parentId,
  }) async {
    assignments.add(collectionId);
    assignments.add(parentId);
    if (failAssign) throw const ApiException('assignment failed');
  }

  @override
  Future<Uint8List> previewVideoCover(String videoId, int timestampMs) async {
    previews++;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jg9sAAAAASUVORK5CYII=',
    );
  }

  @override
  Future<Map<String, dynamic>> setVideoCover(
    String videoId, {
    int? timestampMs,
    String? imagePath,
    Uint8List? imageBytes,
    String? frameId,
  }) async {
    submissions++;
    return {'job_id': 'job'};
  }

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    if (path == 'media-deletions/preview')
      return {
        'revision': 'rev',
        'video_count': 1,
        'organization_count': 0,
        'protected_count': 0,
      };
    if (path == 'media-deletions') {
      deletionOptions.add(Map.from(data as Map));
      if (failDelete) throw const ApiException('delete failed');
      return {'job_id': 'delete-job'};
    }
    return {};
  }

  @override
  Future<void> delete(String path) async {
    deleted.add(path);
    if (failDelete) throw const ApiException('delete failed');
  }
}

Future<void> open(WidgetTester tester, DetailsApi api, Widget screen) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute<bool>(builder: (_) => screen)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  test('metadata draft includes only changed fields and tag IDs', () {
    final data = VideoMetadataRecord.fromJson({
      'metadata': {'title': 'name', 'description': 'keep'},
      'tag_items': [
        {'id': 'one'},
      ],
    });
    expect(data.changes({'title': 'name'}, {'one'}), isEmpty);
    expect(data.changes({'title': 'new'}, {'one'}), {'title': 'new'});
    expect(data.changes({'title': ''}, {}), {
      'title': '',
      'tag_ids': <String>[],
    });
    final parsed = VideoRecord.fromJson({
      'id': 'v',
      'title': 'title',
      'collections': [
        {'name': 'A'},
        {'name': 'B'},
      ],
    });
    expect(
      VideoRecord.fromJson(
        parsed.copyWith(favorited: true).toJson(),
      ).collectionNames,
      ['A', 'B'],
    );
  });
  testWidgets('completed offline content does not start another download', (
    tester,
  ) async {
    late Directory directory;
    late OfflineDatabase db;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('imagefind-cached');
      db = OfflineDatabase(NativeDatabase.memory());
      final file = await File(
        '${directory.path}/video.mp4',
      ).writeAsBytes([1, 2, 3]);
      await db.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: 'video',
          title: 'cached',
          localPath: file.path,
          status: const Value('completed'),
        ),
      );
    });
    addTearDown(() async {
      await tester.runAsync(() async {
        await db.close();
        await directory.delete(recursive: true);
      });
    });
    final done = Completer<void>();
    bool? downloaded;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiProvider.overrideWithValue(DetailsApi()),
          offlineDatabaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  downloaded = await downloadOfflineWithFallback(
                    context,
                    ref,
                    const VideoRecord(
                      id: 'video',
                      title: 'cached',
                      durationMs: 1000,
                      sourceMode: 'encrypted',
                    ),
                  );
                  done.complete();
                },
                child: const Text('download'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('download'));
    for (var attempt = 0; attempt < 20 && !done.isCompleted; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(downloaded, isFalse);
    expect(find.textContaining('已保存到本机'), findsOneWidget);
  });

  testWidgets('cancel editing leaves server metadata untouched', (
    tester,
  ) async {
    final api = DetailsApi();
    await open(
      tester,
      api,
      const VideoEditorScreen(videoId: 'video', field: 'title'),
    );
    await tester.enterText(find.byType(TextField), 'unsaved');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(api.updates, isEmpty);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('cover mask hides remote images', (tester) async {
    final api = DetailsApi()..debugConfigure('http://example.invalid/');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [maskCoversProvider.overrideWith((ref) async => true)],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 200,
              height: 150,
              child: MediaCover(
                api: api,
                url: '/api/v1/frames/frame/thumbnail',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('edit form fits phone and tablet with large text', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    final fontPath = Platform.environment['IMAGEFIND_TEST_FONT'];
    if (fontPath != null)
      await tester.runAsync(() async {
        final bytes = await File(fontPath).readAsBytes();
        final loader = FontLoader('Screenshot')
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
      });
    for (final width in [390.0, 900.0]) {
      tester.view.physicalSize = Size(width, 844);
      final key = GlobalKey();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(DetailsApi())],
          child: RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                fontFamily: fontPath == null ? null : 'Screenshot',
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: const VideoEditorScreen(videoId: 'video'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      await tester.runAsync(() async {
        final image =
            await (key.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '${Directory.systemTemp.path}/imagefind-editor-${width.toInt()}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.scrollUntilVisible(
        find.text('Three'),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull, reason: 'tags width=$width');
    }
  });

  testWidgets(
    'old server cannot accidentally receive a destructive partial edit',
    (tester) async {
      final api = DetailsApi()..raw.remove('metadata_patch_mode');
      await open(
        tester,
        api,
        const VideoEditorScreen(videoId: 'video', field: 'title'),
      );
      expect(find.textContaining('请先更新 ImageFind 服务器'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(api.updates, isEmpty);
    },
  );

  testWidgets(
    'title save failure preserves input and retry only patches title',
    (tester) async {
      final api = DetailsApi()..failSave = true;
      await open(
        tester,
        api,
        const VideoEditorScreen(videoId: 'video', field: 'title'),
      );
      expect(find.text('old title'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'new title');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('save failed'), findsOneWidget);
      expect(find.text('new title'), findsOneWidget);
      expect(api.updates.single, {'title': 'new title'});
      api.failSave = false;
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
    },
  );
  testWidgets('single tag group replaces selection and keeps other group', (
    tester,
  ) async {
    final api = DetailsApi();
    await open(
      tester,
      api,
      const VideoEditorScreen(videoId: 'video', field: 'tags'),
    );
    await tester.tap(find.text('Two'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.updates.single.keys, ['tag_ids']);
    expect(api.updates.single['tag_ids'], unorderedEquals(['t2', 't3']));
  });
  testWidgets('series can select existing name and explicitly clear it', (
    tester,
  ) async {
    final api = DetailsApi();
    await open(
      tester,
      api,
      const VideoEditorScreen(videoId: 'video', field: 'series'),
    );
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Existing series').last);
    await tester.pumpAndSettle();
    expect(find.text('Existing series'), findsWidgets);
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(api.updates.single, {'series': ''});
  });
  testWidgets('collection picker saves nested parent', (tester) async {
    final api = DetailsApi()..failAssign = true;
    await open(tester, api, const VideoCollectionScreen(videoId: 'video'));
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Existing series').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Group / Nested').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('assignment failed'), findsOneWidget);
    api.failAssign = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(api.assignments, ['c1', 'g2', 'c1', 'g2']);
  });
  testWidgets(
    'cover preview submission waits for actual completion and can retry status',
    (tester) async {
      final api = DetailsApi();
      await open(
        tester,
        api,
        const VideoCoverScreen(videoId: 'video', timestampMs: 1000),
      );
      await tester.tap(find.text('预览当前画面'));
      await tester.pumpAndSettle();
      expect(api.previews, 1);
      await tester.tap(find.text('保存封面'));
      await tester.pump();
      await tester.pump();
      expect(api.submissions, 1);
      expect(find.textContaining('封面已排队'), findsOneWidget);
      api.failPoll = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('刷新处理状态'), findsOneWidget);
      api.failPoll = false;
      api.jobStatus = 'completed';
      await tester.tap(find.text('刷新处理状态'));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
      expect(api.submissions, 1);
    },
  );
  testWidgets('cover failure offers resubmission and restore default', (
    tester,
  ) async {
    final api = DetailsApi()..jobStatus = 'failed';
    await open(
      tester,
      api,
      const VideoCoverScreen(videoId: 'video', timestampMs: 0),
    );
    await tester.tap(find.text('预览当前画面'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存封面'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('extract failed'), findsOneWidget);
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    expect(api.deleted, ['videos/video/cover']);
  });
  testWidgets(
    'delete scope is explicit and a failed request keeps confirmation open',
    (tester) async {
      final api = DetailsApi()..failDelete = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const DeleteVideoDialog(
                      videoId: 'video',
                      title: 'Movie',
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      await tester.tap(find.text('预览影响范围'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();
      expect(api.deletionOptions.single['delete_source'], false);
      expect(find.textContaining('delete failed'), findsOneWidget);
      api.failDelete = false;
      await tester.tap(find.text('预览影响范围'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭').last);
      await tester.pumpAndSettle();
      expect(find.byType(DeleteVideoDialog), findsNothing);
    },
  );
}
