import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:imagefind_mobile/src/back_navigation.dart';

void main() {
  test('deep-link parents retain collection level and offline context', () {
    expect(
      fallbackLocation(Uri.parse('/player/v?collection=c&parent=g')),
      '/collection/c?parent=g',
    );
    expect(fallbackLocation(Uri.parse('/collection/c')), '/library');
    expect(
      fallbackLocation(Uri.parse('/offline/player/v')),
      '/offline/catalog',
    );
  });
  for (final stacked in [false, true]) {
    testWidgets('system back returns a detail page, stacked=$stacked', (
      tester,
    ) async {
      var exits = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'SystemNavigator.pop') exits++;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final router = GoRouter(
        initialLocation: stacked ? '/home' : '/detail',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('HOME')),
          ),
          GoRoute(
            path: '/detail',
            builder: (_, _) => const AppBackScope(
              fallback: '/home',
              child: Scaffold(body: Text('DETAIL')),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      if (stacked) {
        router.push('/detail');
        await tester.pumpAndSettle();
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
      expect(exits, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(exits, 1);
    });
  }
  testWidgets('fullscreen refusal and modal closing precede fallback', (
    tester,
  ) async {
    var full = true;
    final router = GoRouter(
      initialLocation: '/detail',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, _) => const Scaffold(body: Text('HOME')),
        ),
        GoRoute(
          path: '/detail',
          builder: (_, _) => AppBackScope(
            fallback: '/home',
            child: Builder(
              builder: (context) {
                AppBackScope.maybeOf(context)!.beforeBack = () async {
                  if (full) {
                    full = false;
                    return true;
                  }
                  return false;
                };
                return Scaffold(
                  body: TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => const AlertDialog(title: Text('MODAL')),
                    ),
                    child: const Text('DETAIL'),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DETAIL'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(full, true);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(full, false);
    expect(find.text('DETAIL'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget);
  });
}
