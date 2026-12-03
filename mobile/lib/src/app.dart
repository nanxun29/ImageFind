import 'screens/general_settings.dart';
import 'back_navigation.dart';
import 'screens/collection_browser.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'models.dart';
import 'recent_searches.dart';
import 'screens/auth_screens.dart';
import 'screens/offline_screen.dart';
import 'screens/offline_catalog_screen.dart';
import 'screens/duplicate_suggestions.dart';
import 'screens/core_screens.dart';
import 'screens/player_screen.dart';
import 'screens/media_screen.dart';
import 'screens/shell.dart';
import 'screens/workbench_screens.dart';
import 'state.dart';
import 'theme.dart';
import 'upload_engine.dart';
import 'transfer_host.dart';

class ImageFindApp extends ConsumerStatefulWidget {
  const ImageFindApp({super.key});
  @override
  ConsumerState<ImageFindApp> createState() => _ImageFindAppState();
}

class _ImageFindAppState extends ConsumerState<ImageFindApp> {
  StreamSubscription<void>? _transferOpens;
  bool _pendingTransferOpen = false;
  @override
  void initState() {
    super.initState();
    if (AndroidTransferHost.supported) {
      _transferOpens = AndroidTransferHost.instance.opens.stream.listen((_) {
        _pendingTransferOpen = true;
        _openTransferCenter();
      });
    }
  }

  void _openTransferCenter() {
    if (_pendingTransferOpen &&
        mounted &&
        ref.read(sessionProvider).stage == SessionStage.authenticated) {
      _pendingTransferOpen = false;
      _router.go('/manage/transfers');
    }
  }

  @override
  void dispose() {
    unawaited(_transferOpens?.cancel());
    _router.dispose();
    super.dispose();
  }

  late final GoRouter _router = GoRouter(
    initialLocation: '/splash',
    routes: [
      GoRoute(
        path: '/offline',
        builder: (context, state) =>
            AppBackScope(fallback: '/home', child: const OfflineScreen()),
      ),
      GoRoute(
        path: '/offline/catalog',
        builder: (context, state) => AppBackScope(
          fallback: '/offline',
          child: const OfflineCatalogScreen(),
        ),
      ),
      GoRoute(
        path: '/offline/catalog/:id',
        builder: (context, state) => AppBackScope(
          fallback: '/offline/catalog',
          child: OfflineCatalogDetailScreen(
            videoId: state.pathParameters['id']!,
          ),
        ),
      ),
      GoRoute(
        path: '/offline/player/:id',
        builder: (context, state) => AppBackScope(
          fallback: fallbackLocation(state.uri),
          child: PlayerScreen(
            videoId: state.pathParameters['id']!,
            offlineOnly: true,
            queue: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).videos
                : const [],
            localSources: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).localSources
                : const {},
            queueOrigin: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).origin
                : 'downloads',
          ),
        ),
      ),
      GoRoute(path: '/splash', builder: (_, _) => const SplashScreen()),
      GoRoute(
        path: '/settings/general',
        builder: (_, _) => const GeneralSettingsScreen(),
      ),
      GoRoute(path: '/connect', builder: (_, _) => const ConnectScreen()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, navigationShell) => AppBackScope(
          fallback: '/home',
          allowExit: navigationShell.currentIndex == 0,
          child: SearchTaskMonitor(
            child: AppShell(navigationShell: navigationShell),
          ),
        ),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/search',
                builder: (_, state) =>
                    SearchScreen(taskId: state.uri.queryParameters['task']),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/library',
                builder: (_, state) =>
                    LibraryScreen(initialTab: state.uri.queryParameters['tab']),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (_, _) => const ProfileScreen(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/player/:id',
        builder: (context, state) => AppBackScope(
          fallback: fallbackLocation(state.uri),
          child: MediaScreen(
            key: ValueKey(state.uri.toString()),
            collectionId: state.uri.queryParameters['collection'],
            collectionLevel: state.uri.queryParameters['scope'] == 'level',
            collectionParentId: state.uri.queryParameters['parent'],
            collectionSort: state.uri.queryParameters['sort'] ?? 'default',
            collectionDescending: state.uri.queryParameters['desc'] == 'true',
            videoId: state.pathParameters['id']!,
            initialVideo: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).video
                : state.extra is VideoRecord
                ? state.extra! as VideoRecord
                : null,
            queue: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).videos
                : const [],
            localSources: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).localSources
                : const {},
            queueOrigin: state.extra is PlaybackListEntry
                ? (state.extra! as PlaybackListEntry).origin
                : 'single',
            startMs: int.tryParse(state.uri.queryParameters['t'] ?? ''),
          ),
        ),
      ),
      GoRoute(
        path: '/favorites',
        builder: (context, state) =>
            AppBackScope(fallback: '/profile', child: const FavoritesScreen()),
      ),
      GoRoute(
        path: '/workbench',
        builder: (context, state) =>
            AppBackScope(fallback: '/profile', child: const WorkbenchScreen()),
      ),
      GoRoute(
        path: '/manage/:section',
        builder: (context, state) => AppBackScope(
          fallback: '/profile',
          child: state.pathParameters['section'] == 'duplicates'
              ? const DuplicateSuggestionsScreen()
              : ManagementSectionScreen(
                  section: state.pathParameters['section']!,
                ),
        ),
      ),
      GoRoute(
        path: '/collection/:id',
        builder: (context, state) => AppBackScope(
          fallback: fallbackLocation(state.uri),
          child: CollectionBrowserScreen(
            id: state.pathParameters['id']!,
            parentId: state.uri.queryParameters['parent'],
            initial: state.extra is CollectionRecord
                ? state.extra! as CollectionRecord
                : null,
          ),
        ),
      ),
      GoRoute(
        path: '/person/:id',
        builder: (context, state) => AppBackScope(
          fallback: fallbackLocation(state.uri),
          child: PersonDetailScreen(
            id: state.pathParameters['id']!,
            initial: state.extra is PersonRecord
                ? state.extra! as PersonRecord
                : null,
          ),
        ),
      ),
    ],
    redirect: (context, state) {
      final session = ref.read(sessionProvider);
      final path = state.matchedLocation;
      if (path == '/connect' && session.stage != SessionStage.booting)
        return null;
      if (path == '/offline' || path.startsWith('/offline/')) return null;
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
    ref.listen<SessionState>(sessionProvider, (_, _) {
      _router.refresh();
      _openTransferCenter();
    });
    ref.watch(eventSyncProvider);
    ref.watch(offlineProgressSyncProvider);
    // Kept alive app-wide so a cold start reconnects interrupted uploads
    // instead of leaving them on the server until their staging space expires.
    ref.watch(deviceUploadProvider.notifier);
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
