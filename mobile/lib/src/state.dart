import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'catalog_memory.dart';
import 'models.dart';
import 'offline_database.dart';
import 'offline_catalog.dart';
import 'transfer_host.dart';

final secureStorageProvider = Provider<FlutterSecureStorage>(
  (ref) => const FlutterSecureStorage(),
);

final apiProvider = Provider<ImageFindApi>(
  (ref) => ImageFindApi(
    ref.watch(secureStorageProvider),
    offlineCatalogFactory: () =>
        OfflineCatalog(ref.read(offlineDatabaseProvider)),
  ),
);
final offlineDatabaseProvider = Provider<OfflineDatabase>((ref) {
  final database = OfflineDatabase();
  ref.onDispose(database.close);
  return database;
});

enum SessionStage { booting, disconnected, login, setup, authenticated }

class SessionState {
  const SessionState({
    this.stage = SessionStage.booting,
    this.status,
    this.error,
    this.busy = false,
  });
  final SessionStage stage;
  final ServerStatus? status;
  final String? error;
  final bool busy;
  SessionState copyWith({
    SessionStage? stage,
    ServerStatus? status,
    String? error,
    bool? busy,
    bool clearError = false,
  }) => SessionState(
    stage: stage ?? this.stage,
    status: status ?? this.status,
    error: clearError ? null : error ?? this.error,
    busy: busy ?? this.busy,
  );
}

class SessionController extends StateNotifier<SessionState> {
  SessionController(this.api) : super(const SessionState()) {
    bootstrap();
  }
  final ImageFindApi api;
  int _operation = 0;

  /// Upper bound for restore/verify so the splash screen can never hang.
  static const bootstrapTimeout = Duration(seconds: 15);

  /// A lossy LAN can lose the first verification requests without the session
  /// actually being invalid; dropping straight to the connect screen there
  /// forced a full manual re-login for a network hiccup.
  static const verificationAttempts = 3;

  Future<void> bootstrap() async {
    final operation = ++_operation;
    if (mounted && operation == _operation)
      state = const SessionState(stage: SessionStage.booting);
    try {
      final hadSession = await api.restore().timeout(bootstrapTimeout);
      if (api.isConfigured && await api.finishPendingOAuth()) {
        if (mounted && operation == _operation)
          state = const SessionState(stage: SessionStage.authenticated);
        return;
      }
      if (!mounted || operation != _operation) return;
      if (!hadSession) {
        if (api.isConfigured) {
          await connect(api.serverRoot!);
        } else {
          state = const SessionState(stage: SessionStage.disconnected);
        }
        return;
      }
      // Restore the normal navigation immediately; verification runs in the
      // background. Network failure must not turn a saved session into login.
      api.preferCachedSession();
      state = const SessionState(stage: SessionStage.authenticated);

      for (var attempt = 0; attempt < verificationAttempts; attempt++) {
        if (attempt > 0)
          await Future<void>.delayed(Duration(seconds: attempt * 2));
        if (!mounted || operation != _operation) return;
        try {
          final verified = await api.verifySession().timeout(bootstrapTimeout);
          if (!mounted || operation != _operation) return;
          if (verified) {
            api.markNetworkAvailable();
            api.catalogMemory.clear();
            state = const SessionState(stage: SessionStage.authenticated);
          } else {
            await api.clearSession();
            if (mounted && operation == _operation)
              state = const SessionState(
                stage: SessionStage.login,
                error: '登录已过期，请重新登录。',
              );
          }
          return;
        } on Object {
          api.markNetworkUnavailable();
        }
      }
      if (mounted && operation == _operation)
        state = const SessionState(stage: SessionStage.authenticated);
    } catch (error) {
      if (!mounted || operation != _operation) return;
      state = SessionState(
        stage: SessionStage.disconnected,
        error: error is ApiException ? error.message : '无法读取登录状态，请重试连接。',
      );
    }
  }

  Future<bool> connect(String url, {bool sameServer = false}) async {
    final previous = state;
    final previousRoot = api.serverRoot;
    final operation = ++_operation;
    state = state.copyWith(busy: true, clearError: true);
    try {
      if (AndroidTransferHost.supported)
        await AndroidTransferHost.instance.command('sessionLost');
      final status = await api.connect(url, sameServer: sameServer);
      final verified = status.configured && await api.verifySession();
      if (!mounted || operation != _operation) return false;
      state = SessionState(
        stage: verified
            ? SessionStage.authenticated
            : status.configured
            ? SessionStage.login
            : SessionStage.setup,
        status: status,
      );
      return true;
    } on Object catch (error) {
      if (!mounted || operation != _operation) return false;
      state = SessionState(
        stage: api.serverRoot != previousRoot
            ? SessionStage.login
            : previous.stage == SessionStage.authenticated
            ? SessionStage.authenticated
            : SessionStage.disconnected,
        error: error is ApiException ? error.message : '连接未完成，请重试。',
      );
      return false;
    }
  }

  Future<bool> authenticate(String password, {required bool remember}) async {
    final operation = ++_operation;
    state = state.copyWith(busy: true, clearError: true);
    try {
      await api.login(
        password,
        setup: state.stage == SessionStage.setup,
        remember: remember,
      );
      if (!mounted || operation != _operation) return false;
      state = const SessionState(stage: SessionStage.authenticated);
      return true;
    } on Object catch (error) {
      if (!mounted || operation != _operation) return false;
      state = state.copyWith(
        busy: false,
        error: error is ApiException ? error.message : '无法保存登录状态，请重试。',
      );
      return false;
    }
  }

  Future<void> cancelOidc() async {
    _operation++;
    await api.cancelOidc();
    if (mounted) state = state.copyWith(busy: false, clearError: true);
  }

  Future<bool> authenticateOidc() async {
    final operation = ++_operation;
    state = state.copyWith(busy: true, clearError: true);
    try {
      await api.loginOidc();
      if (!mounted || operation != _operation) return false;
      state = const SessionState(stage: SessionStage.authenticated);
      return true;
    } catch (error) {
      if (mounted && operation == _operation)
        state = state.copyWith(
          busy: false,
          error: error is ApiException ? error.message : '统一登录未完成，请重试',
        );
      return false;
    }
  }

  Future<void> logout() async {
    final operation = ++_operation;
    if (AndroidTransferHost.supported)
      unawaited(
        AndroidTransferHost.instance
            .command('sessionLost')
            .catchError((Object _) {}),
      );
    await api.logout();
    if (mounted && operation == _operation)
      state = const SessionState(stage: SessionStage.login);
  }
}

final sessionProvider = StateNotifierProvider<SessionController, SessionState>(
  (ref) => SessionController(ref.watch(apiProvider)),
);
final catalogChangesProvider = StreamProvider.family<String, String>((
  ref,
  path,
) {
  final api = ref.watch(apiProvider);
  return api.catalogMemory.changes.where(
    (key) =>
        (key == api.catalogKey(path) || key == '*') &&
        (api.catalogMemory.error(key) == null ||
            api.catalogMemory.peek<Object>(key) != null),
  );
});
final profileProvider = FutureProvider<Map<String, dynamic>>((ref) {
  final session = ref.watch(sessionProvider);
  ref.watch(catalogChangesProvider('profile'));
  if (session.stage != SessionStage.authenticated) return {};
  return ref.watch(apiProvider).getMap('profile');
});

final homeProvider = FutureProvider<HomeFeed>((ref) {
  ref.watch(catalogChangesProvider('home'));
  return ref.watch(apiProvider).home();
});
final videosProvider = FutureProvider<List<VideoRecord>>((ref) {
  ref.watch(catalogChangesProvider('videos'));
  return ref.watch(apiProvider).videos();
});
final collectionsProvider = FutureProvider<List<CollectionRecord>>((ref) {
  ref.watch(catalogChangesProvider('collections'));
  return ref.watch(apiProvider).collections();
});
final peopleProvider = FutureProvider<List<PersonRecord>>((ref) {
  ref.watch(catalogChangesProvider('people'));
  return ref.watch(apiProvider).people();
});
final maskCoversProvider = FutureProvider<bool>((ref) async {
  ref.watch(catalogChangesProvider('preferences'));
  return (await ref
          .watch(apiProvider)
          .catalogMap('preferences'))['mask_covers'] ==
      true;
});

final eventRevisionProvider = StateProvider<int>((ref) => 0);

final eventSyncProvider = Provider<void>((ref) {
  if (ref.watch(sessionProvider).stage != SessionStage.authenticated) return;
  var stopped = false;
  StreamSubscription<Map<String, dynamic>>? subscription;
  Timer? reconnect;
  var attempts = 0;
  final catalogRefresh = CatalogEventRefresh(() {
    if (!stopped)
      ref
          .read(apiProvider)
          .catalogMemory
          .invalidate((key) => !key.startsWith('preferences?'));
  });
  void connect() {
    if (stopped) return;
    subscription = ref
        .read(apiProvider)
        .events()
        .listen(
          (event) {
            attempts = 0;
            final topic = event['topic'];
            if (topic == 'connected') return;
            if (topic == 'jobs') {
              // Task progress belongs to task screens, never all media catalogs.
              ref.read(eventRevisionProvider.notifier).state++;
              catalogRefresh.add(event);
              return;
            }
            catalogRefresh.add(event);
          },
          onError: (_) {
            if (stopped) return;
            attempts++;
            final seconds = (1 << attempts.clamp(0, 5)).clamp(2, 30);
            reconnect?.cancel();
            reconnect = Timer(Duration(seconds: seconds), connect);
          },
          onDone: () {
            if (!stopped) {
              reconnect?.cancel();
              reconnect = Timer(const Duration(seconds: 2), connect);
            }
          },
          cancelOnError: true,
        );
  }

  connect();
  ref.onDispose(() {
    stopped = true;
    reconnect?.cancel();
    catalogRefresh.dispose();
    subscription?.cancel();
  });
});

class ThemeModeController extends StateNotifier<ThemeMode> {
  ThemeModeController() : super(ThemeMode.system) {
    unawaited(_load());
  }
  bool _changed = false;
  Future<void> _load() async {
    final name = (await SharedPreferences.getInstance()).getString(
      'theme-mode',
    );
    if (mounted && !_changed)
      state = ThemeMode.values.firstWhere(
        (v) => v.name == name,
        orElse: () => ThemeMode.system,
      );
  }

  void set(ThemeMode value) {
    _changed = true;
    state = value;
    unawaited(
      SharedPreferences.getInstance().then(
        (p) => p.setString('theme-mode', value.name),
      ),
    );
  }
}

final themeModeProvider = StateNotifierProvider<ThemeModeController, ThemeMode>(
  (ref) => ThemeModeController(),
);

final offlineProgressSyncProvider = Provider<void>((ref) {
  if (ref.watch(sessionProvider).stage != SessionStage.authenticated) return;
  final api = ref.watch(apiProvider);
  void sync() =>
      unawaited(api.flushOfflineProgress().catchError((Object _) {}));
  sync();
  final timer = Timer.periodic(const Duration(seconds: 30), (_) => sync());
  ref.onDispose(timer.cancel);
});
