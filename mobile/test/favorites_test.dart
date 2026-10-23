import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/state.dart';

class FavoriteApi extends ImageFindApi {
  FavoriteApi() : super(const FlutterSecureStorage());
  Map<String, dynamic>? requested;
  @override
  Future<CatalogPage<VideoRecord>> videosPage({
    String? cursor,
    Map<String, dynamic> query = const {},
  }) async {
    requested = query;
    return const CatalogPage([], null);
  }
}

void main() {
  testWidgets('favorites entry requests favorite time ordering', (
    tester,
  ) async {
    final api = FavoriteApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: FavoritesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('我的收藏'), findsOneWidget);
    expect(api.requested, containsPair('favorite', true));
    expect(api.requested, containsPair('sort', 'favorited'));
  });
  test('favorite time survives offline serialization', () {
    final video = VideoRecord.fromJson({
      'id': 'v',
      'favorited': true,
      'favorited_at': '2026-10-01',
    });
    expect(VideoRecord.fromJson(video.toJson()).favoritedAt, '2026-10-01');
    expect(video.copyWith(progressMs: 100).favoritedAt, '2026-10-01');
    expect(video.copyWith(favorited: false).favoritedAt, isNull);
  });
}
