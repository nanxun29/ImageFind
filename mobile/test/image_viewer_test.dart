import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/media_screen.dart';
import 'package:imagefind_mobile/src/screens/player_screen.dart';
import 'package:imagefind_mobile/src/state.dart';

class _ImageApi extends ImageFindApi {
  _ImageApi() : super(const FlutterSecureStorage());
  final changes = <Map<String, dynamic>>[];
  @override
  Future<VideoRecord> video(String videoId, {bool force = false}) async =>
      VideoRecord.fromJson({'id': videoId, 'title': 'HEIC 照片',
        'media_type': 'image', 'image_format': 'HEIC', 'width': 4032,
        'height': 3024, 'preview_url': 'https://example.test/photo.webp'});
  @override
  Future<void> updateVideoState(String videoId, Map<String, dynamic> data) async {
    changes.add(data);
  }
}

void main() {
  testWidgets('media route opens zoomable image and favorite without player', (tester) async {
    final api = _ImageApi();
    final router = GoRouter(initialLocation: '/player/photo', routes: [
      GoRoute(path: '/player/:id', builder: (_, state) => MediaScreen(videoId: state.pathParameters['id']!)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    expect(find.byType(ImageMediaScreen), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.text('HEIC 照片'), findsOneWidget);
    await tester.tap(find.byTooltip('收藏'));
    await tester.pumpAndSettle();
    expect(api.changes, [{'favorited': true}]);
    expect(find.byTooltip('取消收藏'), findsOneWidget);
    await tester.tap(find.byTooltip('图片信息'));
    await tester.pumpAndSettle();
    expect(find.textContaining('4032 × 3024'), findsOneWidget);
    expect(find.byTooltip('下载图片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
