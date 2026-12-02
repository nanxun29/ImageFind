import 'dart:io';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/player_surface.dart';
import 'package:imagefind_mobile/src/screens/player_screen.dart';
import 'package:imagefind_mobile/src/state.dart';

class NoNetworkApi extends ImageFindApi {
  NoNetworkApi() : super(const FlutterSecureStorage());
  final requests = <String>[];
  @override
  Future<dynamic> getDynamic(String path, {Map<String, dynamic>? query}) async {
    requests.add(path);
    throw StateError('Offline playback requested $path');
  }

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    requests.add(path);
    throw StateError('Offline playback posted $path');
  }

  @override
  Future<void> rememberPlayback(String id, int position, bool completed) async {
    requests.add('rememberPlayback');
    throw StateError('Offline progress must stay local');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const sample = String.fromEnvironment('SMOKE_VIDEO_URL');
  testWidgets(
    'complete offline player seeks, retries and keeps recovery local',
    (tester) async {
      final client = HttpClient();
      final response = await (await client.getUrl(Uri.parse(sample))).close();
      final file = File(
        '${(await getTemporaryDirectory()).path}/offline-recovery.mp4',
      );
      await response.pipe(file.openWrite());
      client.close(force: true);
      final db = OfflineDatabase(), api = NoNetworkApi();
      const video = VideoRecord(
        id: 'offline-recovery',
        title: '离线播放回归',
        durationMs: 30000,
        width: 640,
        height: 360,
      );
      await db.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: file.path,
          status: const Value('completed'),
        ),
      );
      debugPrint('OFFLINE_NETWORK_TEST_READY');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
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

      PlayerSurface surface() =>
          tester.widget<PlayerSurface>(find.byType(PlayerSurface));
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiProvider.overrideWithValue(api),
              offlineDatabaseProvider.overrideWithValue(db),
            ],
            child: const MaterialApp(
              home: PlayerScreen(
                videoId: 'offline-recovery',
                initialVideo: video,
                offlineOnly: true,
              ),
            ),
          ),
        );
        await until(
          () =>
              find.byType(PlayerSurface).evaluate().isNotEmpty &&
              !surface().waitingForMedia &&
              !surface().loading &&
              surface().error == null,
          'local first frame',
          seconds: 45,
        );
        expect(surface().routeLabel, '离线');
        expect(api.requests, isEmpty);
        await surface().player.pause();
        await until(() => !surface().player.state.playing, 'pause before seek');
        await surface().onSeek!(const Duration(seconds: 10));
        await until(
          () =>
              !surface().seeking &&
              (surface().player.state.position.inMilliseconds - 10000).abs() <
                  1200,
          'paused seek must actually execute',
        );
        expect(surface().player.state.playing, isFalse);
        final first = surface().onSeek!(const Duration(seconds: 2));
        final middle = surface().onSeek!(const Duration(seconds: 18));
        final last = surface().onSeek!(const Duration(seconds: 6));
        await Future.wait([first, middle, last]);
        await until(
          () =>
              !surface().seeking &&
              (surface().player.state.position.inMilliseconds - 6000).abs() <
                  1200,
          'latest rapid seek',
        );
        surface().onRecovery();
        await tester.pumpAndSettle();
        expect(find.text('服务器兼容预览'), findsNothing);
        expect(find.text('经服务器播放'), findsNothing);
        await tester.tap(find.text('重新播放'));
        await tester.pump();
        await until(
          () => !surface().waitingForMedia && surface().error == null,
          'local retry',
        );
        await surface().player.pause();
        await until(() => !surface().player.state.playing, 'pause after reopen');
        await surface().onSeek!(const Duration(seconds: 14));
        await until(
          () =>
              !surface().seeking &&
              (surface().player.state.position.inMilliseconds - 14000).abs() <
                  1200,
          'seek after media reopen',
        );
        expect(api.requests, isEmpty);
        expect(find.text('缓冲 99%'), findsNothing);
        debugPrint(
          'OFFLINE_PLAYER_RECOVERY_PASS position=${surface().player.state.position} api_requests=${api.requests.length}',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 200));
        await db.close();
        await file.delete();
      }
    },
    skip: sample.isEmpty,
  );
}
