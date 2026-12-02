import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/player_surface.dart';
import 'package:imagefind_mobile/src/screens/player_screen.dart';
import 'package:imagefind_mobile/src/state.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const server = String.fromEnvironment('SMOKE_SERVER_URL');
  const password = String.fromEnvironment('SMOKE_SERVER_PASSWORD');
  testWidgets(
    'complete player seeks through authenticated server streaming',
    (tester) async {
      final api = ImageFindApi(const FlutterSecureStorage())
        ..debugConfigure(server);
      await api.login(password, remember: false);
      final video = (await api.videos()).firstWhere(
        (v) => v.durationMs >= 6000,
      );
      final database = OfflineDatabase(NativeDatabase.memory());
      PlayerSurface surface() =>
          tester.widget<PlayerSurface>(find.byType(PlayerSurface));
      Future<void> until(
        bool Function() predicate,
        String reason, {
        int seconds = 20,
      }) async {
        final end = DateTime.now().add(Duration(seconds: seconds));
        while (!predicate() && DateTime.now().isBefore(end)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(predicate(), isTrue, reason: reason);
      }

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiProvider.overrideWithValue(api),
              offlineDatabaseProvider.overrideWithValue(database),
            ],
            child: MaterialApp(
              home: PlayerScreen(videoId: video.id, initialVideo: video),
            ),
          ),
        );
        await until(
          () =>
              find.byType(PlayerSurface).evaluate().isNotEmpty &&
              !surface().waitingForMedia &&
              !surface().loading &&
              surface().error == null,
          'server first frame',
          seconds: 45,
        );
        expect(surface().routeLabel, '中转');
        await surface().player.pause();
        await until(() => !surface().player.state.playing, 'pause');
        await surface().onSeek!(const Duration(seconds: 3));
        await until(
          () =>
              !surface().seeking &&
              (surface().player.state.position.inMilliseconds - 3000).abs() <
                  1000,
          'server seek must execute',
        );
        expect(surface().player.state.playing, isFalse);
        final first = surface().onSeek!(const Duration(seconds: 1));
        final last = surface().onSeek!(const Duration(seconds: 2));
        await Future.wait([first, last]);
        await until(
          () =>
              !surface().seeking &&
              (surface().player.state.position.inMilliseconds - 2000).abs() <
                  1000,
          'latest server seek',
        );
        expect(surface().error, isNull);
        debugPrint(
          'PROXY_PLAYER_SEEK_PASS route=${surface().routeLabel} position=${surface().player.state.position}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 200));
        await database.close();
      }
    },
    skip: server.isEmpty || password.isEmpty,
  );
}
