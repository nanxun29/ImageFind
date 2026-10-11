import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'models.dart';
import 'offline_database.dart';
import 'transfer_host.dart';

final secureStorageProvider = Provider<FlutterSecureStorage>(
  (ref) => const FlutterSecureStorage(),
);

final apiProvider = Provider<ImageFindApi>(
  (ref) => ImageFindApi(ref.watch(secureStorageProvider)),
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

  /// Upper bound for restore/verify so the splash screen can never hang.
  static const bootstrapTimeout = Duration(seconds: 15);

  /// A lossy LAN can lose the first verification requests without the session
  /// actually being invalid; dropping straight to the connect screen there
  /// forced a full manual re-login for a network hiccup.
  static const verificationAttempts = 3;

  Future<void> bootstrap() async {
    try {
      final hadSession = await api.restore().timeout(bootstrapTimeout);
      if (!hadSession) {
        if (mounted)
          state = const SessionState(stage: SessionStage.disconnected);
        return;
      }
      var verified = false;
      for (
        var attempt = 0;
        attempt < verificationAttempts && !verified;
        attempt++
      ) {
        if (attempt > 0) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
        }
        try {
          verified = await api.verifySession().timeout(bootstrapTimeout);
        } on Object {
          if (!mounted) return;
          verified = false;
        }
      }
      if (!mounted) return;
      state = verified
          ? const SessionState(stage: SessionStage.authenticated)
          : const SessionState(stage: SessionStage.disconnected);
    } catch (error) {
      if (!mounted) return;
      state = SessionState(
        stage: SessionStage.disconnected,
        error: error is ApiException ? error.message : '未能恢复上次的登录状态，请重新连接服务器。',
      );
    }
  }

  Future<bool> connect(String url) async {
    state = state.copyWith(busy: true, clearError: true);
    try {
      if (AndroidTransferHost.supported)
        await AndroidTransferHost.instance.command('sessionLost');
      final status = await api.connect(url);
      state = SessionState(
        stage: status.configured ? SessionStage.login : SessionStage.setup,
        status: status,
      );
      return true;
    } on ApiException catch (error) {
      state = SessionState(
        stage: SessionStage.disconnected,
        error: error.message,
      );
      return false;
    }
  }

  Future<bool> authenticate(String password, {required bool remember}) async {
    state = state.copyWith(busy: true, clearError: true);
    try {
      await api.login(
        password,
        setup: state.stage == SessionStage.setup,
        remember: remember,
      );
      state = const SessionState(stage: SessionStage.authenticated);
      return true;
    } on ApiException catch (error) {
      state = state.copyWith(busy: false, error: error.message);
      return false;
    }
  }

  Future<void> logout() async {
    if (AndroidTransferHost.supported)
      await AndroidTransferHost.instance.command('sessionLost');
    await api.logout();
    state = const SessionState(stage: SessionStage.disconnected);
  }
}

final sessionProvider = StateNotifierProvider<SessionController, SessionState>(
  (ref) => SessionController(ref.watch(apiProvider)),
);
final homeProvider = FutureProvider<HomeFeed>(
  (ref) => ref.watch(apiProvider).home(),
);
final videosProvider = FutureProvider<List<VideoRecord>>(
  (ref) => ref.watch(apiProvider).videos(),
);
final collectionsProvider = FutureProvider<List<CollectionRecord>>(
  (ref) => ref.watch(apiProvider).collections(),
);
final peopleProvider = FutureProvider<List<PersonRecord>>(
  (ref) => ref.watch(apiProvider).people(),
);

final eventRevisionProvider = StateProvider<int>((ref) => 0);

final eventSyncProvider = Provider<void>((ref) {
  if (ref.watch(sessionProvider).stage != SessionStage.authenticated) return;
  var stopped = false;
  StreamSubscription<Map<String, dynamic>>? subscription;
  Timer? reconnect;
  var attempts = 0;

  void connect() {
    if (stopped) return;
    subscription = ref
        .read(apiProvider)
        .events()
        .listen(
          (_) {
            attempts = 0;
            ref.read(eventRevisionProvider.notifier).state++;
            ref.invalidate(homeProvider);
            ref.invalidate(videosProvider);
            ref.invalidate(collectionsProvider);
            ref.invalidate(peopleProvider);
          },
          onError: (_) {
            if (stopped) return;
            attempts++;
            final seconds = (1 << attempts.clamp(0, 5)).clamp(2, 30);
            reconnect = Timer(Duration(seconds: seconds), connect);
          },
          onDone: () {
            if (!stopped)
              reconnect = Timer(const Duration(seconds: 2), connect);
          },
          cancelOnError: true,
        );
  }

  connect();
  ref.onDispose(() {
    stopped = true;
    reconnect?.cancel();
    subscription?.cancel();
  });
});

class ThemeModeController extends StateNotifier<ThemeMode> {
  ThemeModeController() : super(ThemeMode.system);
  void set(ThemeMode value) => state = value;
}

final themeModeProvider = StateNotifierProvider<ThemeModeController, ThemeMode>(
  (ref) => ThemeModeController(),
);
