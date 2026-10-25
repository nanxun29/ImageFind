import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/screens/shell.dart';
import 'package:imagefind_mobile/src/theme.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/widgets.dart';
import 'package:imagefind_mobile/src/scroll_to_top.dart';

void main() {
  testWidgets(
    'selecting Home from another tab does not request scroll to top',
    (tester) async {
      var requests = 0;
      void count() => requests++;
      appScrollToTop.addListener(count);
      addTearDown(() => appScrollToTop.removeListener(count));
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: AppShell.preview(index: 1, child: SizedBox()),
          ),
        ),
      );
      await tester.tap(find.text('首页').last);
      await tester.pump();
      expect(requests, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reselecting current bottom tab scrolls up without replacing content',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTheme(Brightness.light, TargetPlatform.android),
            home: AppShell.preview(
              index: 0,
              child: ScrollToTopRegion(
                controller: controller,
                child: ListView.builder(
                  controller: controller,
                  itemExtent: 80,
                  itemCount: 60,
                  itemBuilder: (_, index) => Text('row-$index'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -900));
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      await tester.tap(find.text('首页').last);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(find.text('row-0'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('formats media duration', () {
    expect(formatDuration(1845000), '30:45');
    expect(formatDuration(3723000), '1:02:03');
  });

  testWidgets('selected navigation has no bubble', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, TargetPlatform.android),
        home: Scaffold(
          bottomNavigationBar: NavigationBar(
            selectedIndex: 0,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                label: '首页',
              ),
              NavigationDestination(icon: Icon(Icons.search), label: '搜索'),
            ],
          ),
        ),
      ),
    );
    final theme = NavigationBarTheme.of(
      tester.element(find.byType(NavigationBar)),
    );
    expect(theme.indicatorColor, Colors.transparent);
  });

  testWidgets('phone shell and search fit a 390dp viewport', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, TargetPlatform.android),
          home: const AppShell.preview(index: 1, child: SearchScreen()),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(NavigationBar), findsOneWidget);
    final field = tester.getRect(find.byType(TextField));
    expect(field.left, greaterThanOrEqualTo(6));
    expect(field.right, lessThan(340));
    final navigation = tester.getRect(find.byType(NavigationBar));
    expect(navigation.left, 0);
    expect(navigation.right, 390);
  });

  testWidgets('primary navigation stays mounted while branches switch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => AppShell(navigationShell: shell),
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/home',
                  builder: (_, _) => const Scaffold(body: Text('HOME')),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/search',
                  builder: (_, _) => const Scaffold(body: Text('SEARCH')),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/library',
                  builder: (_, _) => const Scaffold(body: Text('LIBRARY')),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/profile',
                  builder: (_, _) => const Scaffold(body: Text('PROFILE')),
                ),
              ],
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: buildTheme(Brightness.light, TargetPlatform.android),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final navigationBefore = tester.element(
      find.byKey(const ValueKey('primary-navigation-bar')),
    );

    await tester.tap(find.text('搜索').last);
    await tester.pump();

    final navigationAfter = tester.element(
      find.byKey(const ValueKey('primary-navigation-bar')),
    );
    expect(identical(navigationBefore, navigationAfter), isTrue);
    expect(find.text('SEARCH'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('video grid fits long titles at common widths and 200% text', (
    tester,
  ) async {
    final api = ImageFindApi(const FlutterSecureStorage());
    final videos = List.generate(
      6,
      (index) => VideoRecord(
        id: 'video-$index',
        title: '这是一个非常非常长的视频标题 Long video title number $index',
        durationMs: 120000,
      ),
    );
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final width in [320.0, 390.0, 768.0]) {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [maskCoversProvider.overrideWith((ref) async => false)],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, TargetPlatform.android),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 1200),
                textScaler: const TextScaler.linear(2),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: MediaGrid(items: videos, api: api),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'width=$width');
    }
  });
}
