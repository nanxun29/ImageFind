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
import 'package:imagefind_mobile/src/screens/media_screen.dart';
import 'package:imagefind_mobile/src/screens/general_settings.dart';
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
      final file = File(
        '${(await getTemporaryDirectory()).path}/offline-recovery.mp4',
      );
      if (!await file.exists()) {
        final client = HttpClient();
        try {
          final response = await (await client.getUrl(
            Uri.parse(sample),
          )).close();
          await response.pipe(file.openWrite());
        } finally {
          client.close(force: true);
        }
      }
      final db = OfflineDatabase(), api = NoNetworkApi();
      api.debugConfigure('http://127.0.0.1:1');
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
      const nextVideo = VideoRecord(
        id: 'offline-recovery-next',
        title: '第二集',
        durationMs: 30000,
        width: 640,
        height: 360,
      );
      await db.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: nextVideo.id,
          title: nextVideo.title,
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
              maskCoversProvider.overrideWith((ref) async => false),
            ],
            child: const MaterialApp(
              // No initial metadata: old downloads must resolve locally before
              // any online detail request is attempted.
              home: MediaScreen(
                videoId: 'offline-recovery',
                queue: [video, nextVideo],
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
        await until(
          () => !surface().player.state.playing,
          'pause after reopen',
        );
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
        final engine = surface().player;
        surface().onNext!();
        await until(
          () =>
              surface().mediaId == nextVideo.id &&
              !surface().loading &&
              !surface().waitingForMedia,
          'next episode in place',
          seconds: 45,
        );
        expect(
          identical(engine, surface().player),
          isTrue,
          reason: 'changing an episode must keep the decoder and page',
        );
        surface().onPrevious!();
        await until(
          () =>
              surface().mediaId == video.id &&
              !surface().loading &&
              !surface().waitingForMedia,
          'previous episode in place',
          seconds: 45,
        );
        await surface().onSeek!(const Duration(milliseconds: 29500));
        await surface().player.play();
        await until(
          () =>
              surface().mediaId == nextVideo.id &&
              !surface().loading &&
              !surface().waitingForMedia,
          'automatic next episode',
          seconds: 30,
        );
        await surface().player.pause();
        expect(api.requests, isEmpty);
        debugPrint('OFFLINE_QUEUE_AUTOPLAY_PASS api_requests=0');
        final controller = surface().controller;
        final positionBeforeRotation = engine.state.position;
        surface().onFullscreen();
        await until(() => surface().fullscreen, 'enter full screen');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 2)),
        );
        await tester.pump();
        debugPrint('CAPTURE_FULLSCREEN_LANDSCAPE');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 3)),
        );
        surface().onOrientation!();
        await until(
          () =>
              tester.view.physicalSize.height > tester.view.physicalSize.width,
          'switch to portrait fullscreen',
        );
        expect(identical(controller, surface().controller), isTrue);
        expect(identical(engine, surface().player), isTrue);
        expect(
          (engine.state.position - positionBeforeRotation).inMilliseconds.abs(),
          lessThan(1500),
        );
        debugPrint('CAPTURE_FULLSCREEN_PORTRAIT');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 3)),
        );
        surface().onOrientation!();
        await until(
          () =>
              tester.view.physicalSize.width > tester.view.physicalSize.height,
          'switch back to landscape fullscreen',
        );
        expect(identical(controller, surface().controller), isTrue);
        surface().onFullscreen();
        await until(() => !surface().fullscreen, 'leave full screen');
        expect(api.requests, isEmpty);
        debugPrint(
          'OFFLINE_ROTATION_PASS retained_engine=true retained_controller=true',
        );
        if (const bool.fromEnvironment('SMOKE_CAPTURE_UI')) {
          if (find.byTooltip('播放队列').evaluate().isEmpty) {
            final picture = tester.getRect(
              find.byKey(const Key('player-picture-gestures')),
            );
            await tester.tapAt(picture.topLeft + const Offset(65, 75));
            await tester.pump();
          }
          debugPrint('CAPTURE_PLAYER_READY');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(seconds: 5)),
          );
          surface().onQueue!();
          await tester.pumpAndSettle();
          await until(
            () => find.byType(Image).evaluate().length >= 2,
            'offline queue thumbnails resolve locally',
          );
          final covers = tester
              .widgetList<Image>(find.byType(Image))
              .map((image) => image.image)
              .toList();
          final queueContext = tester.element(find.byType(PlayerSurface));
          await tester.runAsync(
            () => Future.wait(
              covers.map((cover) => precacheImage(cover, queueContext)),
            ),
          );
          await tester.pump();
          expect(
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .where((image) => image.image != null)
                .length,
            greaterThanOrEqualTo(2),
          );
          expect(api.requests, isEmpty);
          debugPrint('CAPTURE_QUEUE_READY');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(seconds: 5)),
          );
          await tester.tap(find.text('第二集').last);
          await tester.pumpAndSettle();
          final page = tester.element(find.byType(PlayerSurface));
          Navigator.of(page).push(
            MaterialPageRoute<void>(
              builder: (_) => const GeneralSettingsScreen(),
            ),
          );
          await tester.pumpAndSettle();
          debugPrint('CAPTURE_SETTINGS_READY');
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(seconds: 5)),
          );
        }

        debugPrint(
          'OFFLINE_PLAYER_RECOVERY_PASS position=${engine.state.position} api_requests=${api.requests.length}',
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
