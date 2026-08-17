import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'models.dart';
import 'screens/auth_screens.dart';
import 'screens/core_screens.dart';
import 'screens/player_screen.dart';
import 'screens/shell.dart';
import 'screens/workbench_screens.dart';
import 'state.dart';
import 'theme.dart';

class ImageFindApp extends ConsumerStatefulWidget {
  const ImageFindApp({super.key});
  @override
  ConsumerState<ImageFindApp> createState() => _ImageFindAppState();
}

class _ImageFindAppState extends ConsumerState<ImageFindApp> {
  late final GoRouter _router = GoRouter(
    initialLocation: '/splash',
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/connect', builder: (_, _) => const ConnectScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      GoRoute(
        path: '/home',
        builder: (_, _) => const AppShell(index: 0, child: HomeScreen()),
      ),
      GoRoute(
        path: '/search',
        builder: (_, _) => const AppShell(index: 1, child: SearchScreen()),
      ),
      GoRoute(
        path: '/library',
        builder: (_, _) => const AppShell(index: 2, child: LibraryScreen()),
      ),
      GoRoute(
        path: '/profile',
        builder: (_, _) => const AppShell(index: 3, child: ProfileScreen()),
      ),
      GoRoute(
        path: '/player/:id',
        builder: (_, state) => PlayerScreen(
          videoId: state.pathParameters['id']!,
          initialVideo: state.extra is VideoRecord
              ? state.extra! as VideoRecord
              : null,
          startMs: int.tryParse(state.uri.queryParameters['t'] ?? '') ?? 0,
        ),
      ),
      GoRoute(path: '/workbench', builder: (_, _) => const WorkbenchScreen()),
      GoRoute(
        path: '/manage/:section',
        builder: (_, state) =>
            ManagementSectionScreen(section: state.pathParameters['section']!),
      ),
      GoRoute(
        path: '/collection/:id',
        builder: (_, state) => CollectionDetailScreen(
          id: state.pathParameters['id']!,
          initial: state.extra is CollectionRecord
              ? state.extra! as CollectionRecord
              : null,
        ),
      ),
      GoRoute(
        path: '/person/:id',
        builder: (_, state) => PersonDetailScreen(
          id: state.pathParameters['id']!,
          initial: state.extra is PersonRecord
              ? state.extra! as PersonRecord
              : null,
        ),
      ),
    ],
    redirect: (context, state) {
      final session = ref.read(sessionProvider);
      final path = state.matchedLocation;
      final authPath =
          path == '/splash' || path == '/connect' || path == '/login';
      switch (session.stage) {
        case SessionStage.booting:
          return path == '/splash' ? null : '/splash';
        case SessionStage.disconnected:
          return path == '/connect' ? null : '/connect';
        case SessionStage.login:
        case SessionStage.setup:
          return path == '/login' ? null : '/login';
        case SessionStage.authenticated:
          return authPath ? '/home' : null;
      }
    },
  );

  @override
  Widget build(BuildContext context) {
    ref.listen<SessionState>(sessionProvider, (_, _) => _router.refresh());
    ref.watch(eventSyncProvider);
    final themeMode = ref.watch(themeModeProvider);
    return MaterialApp.router(
      title: 'ImageFind',
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: buildTheme(Brightness.light, TargetPlatform.android),
      darkTheme: buildTheme(Brightness.dark, TargetPlatform.android),
      routerConfig: _router,
      builder: (context, child) {
        final platform = Theme.of(context).platform;
        final brightness = Theme.of(context).brightness;
        return Theme(
          data: buildTheme(brightness, platform),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
