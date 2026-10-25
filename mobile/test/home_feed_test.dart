import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/state.dart';

class HomeApi extends ImageFindApi {
  HomeApi() : super(const FlutterSecureStorage());
  final calls = <String>[];
  @override
  Future<CatalogPage<VideoRecord>> homePage(
    String channel, {
    String? cursor,
  }) async {
    calls.add(channel);
    return CatalogPage(
      List.generate(
        24,
        (index) => VideoRecord.fromJson({
          'id': '$channel-$index',
          'title': '$channel-$index',
          'display_name': '$channel-$index',
        }),
      ),
      null,
    );
  }
}

void main() {
  for (final width in [390.0, 600.0, 1024.0]) {
    testWidgets('home account avatar adapts at $width', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiProvider.overrideWithValue(HomeApi()),
            profileProvider.overrideWith(
              (ref) async => {
                'nickname': '验收',
                'avatar': {'text': '验'},
              },
            ),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byType(AccountAvatar),
        width < 600 ? findsOneWidget : findsNothing,
      );
      expect(find.text('南'), findsNothing);
      if (width < 600) {
        final touch = find
            .ancestor(
              of: find.byType(AccountAvatar),
              matching: find.byType(InkWell),
            )
            .first;
        expect(tester.getSize(touch).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(touch).height, greaterThanOrEqualTo(48));
      }
      expect(find.text('验'), width < 600 ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'home channels request distinct streams and preserve loaded recommendation',
    (tester) async {
      final api = HomeApi();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, ['recommended']);
      expect(find.text('recommended-0'), findsOneWidget);
      expect(find.text('最近加入'), findsNothing);
      await tester.tap(find.text('最新'));
      await tester.pumpAndSettle();
      expect(find.text('latest-0'), findsOneWidget);
      await tester.tap(find.text('待整理'));
      await tester.pumpAndSettle();
      expect(find.text('unorganized-0'), findsOneWidget);
      await tester.tap(find.text('推荐'));
      await tester.pumpAndSettle();
      expect(find.text('recommended-0'), findsOneWidget);
      expect(api.calls, ['recommended', 'latest', 'unorganized']);
      expect(tester.takeException(), isNull);
    },
  );
}
