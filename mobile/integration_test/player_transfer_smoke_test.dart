import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/screens/player_screen.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sodium_libs/sodium_libs.dart';
import 'package:imagefind_mobile/src/direct_media.dart';
import 'package:imagefind_mobile/src/media_engine.dart';
import 'package:imagefind_mobile/src/player_surface.dart';

class _DirectScreenApi extends ImageFindApi {
  _DirectScreenApi(this.record, this.source)
    : super(const FlutterSecureStorage());
  final VideoRecord record;
  final DirectAccessManifest Function() source;
  @override
  String get serverRoot => 'http://127.0.0.1';
  @override
  Future<VideoRecord> video(String id, {bool force = false}) async => record;
  @override
  Future<DirectAccessManifest> createDirectAccess(
    String id, {
    required String purpose,
  }) async => source();
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async => {'items': <dynamic>[]};
  @override
  Future<dynamic> getDynamic(
    String path, {
    Map<String, dynamic>? query,
  }) async => <dynamic>[];
  @override
  Future<void> rememberPlayback(
    String id,
    int position,
    bool completed,
  ) async {}
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const sampleUrl = String.fromEnvironment('SMOKE_VIDEO_URL');
  testWidgets(
    'native decoder, local thumbnail, encrypted range playback and seek',
    (tester) async {
      Future<void> waitFor(bool Function() condition, String reason) async {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!condition() && DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(condition(), isTrue, reason: reason);
      }

      final client = HttpClient();
      final response = await (await client.getUrl(
        Uri.parse(sampleUrl),
      )).close();
      final bytes = await response.fold<BytesBuilder>(
        BytesBuilder(),
        (out, chunk) => out..add(chunk),
      );
      client.close(force: true);
      final root = await getTemporaryDirectory();
      final file = File('${root.path}/playback-smoke.mp4');
      await file.writeAsBytes(bytes.takeBytes());
      final thumbnail = await const MethodChannel(
        'imagefind/thumbnails',
      ).invokeMethod<Uint8List>('extract', {'path': file.path});
      expect(
        thumbnail?.length ?? 0,
        greaterThan(1000),
        reason: 'Native background thumbnail extraction',
      );
      await ensureMediaEngine();
      final player = Player(
        configuration: const PlayerConfiguration(logLevel: MPVLogLevel.debug),
      );
      final logs = player.stream.log.listen(
        (entry) => debugPrint("MPV: ${entry.prefix} ${entry.text.trim()}"),
      );
      final playbackErrors = <String>[];
      final errors = player.stream.error.listen((message) {
        playbackErrors.add(message);
        debugPrint("NATIVE_PLAYBACK_ERROR: $message");
      });
      final controller = createPlaybackVideoController(
        player,
        surfaceOutput: true,
      );
      var fullscreen = false;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: SafeArea(
                child: Center(
                  child: SizedBox(
                    height: fullscreen ? 500 : 250,
                    child: PlayerSurface(
                      player: player,
                      controller: controller,
                      title: '播放与手势验证',
                      loading: false,
                      fullscreen: fullscreen,
                      onFullscreen: () =>
                          setState(() => fullscreen = !fullscreen),
                      onBack: () {},
                      onRecovery: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await player.open(Media(file.path));
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 20),
      );
      await tester.pump(const Duration(seconds: 2));
      expect(player.state.width, greaterThan(0));
      expect(player.state.position, greaterThan(Duration.zero));
      await player.pause();
      await waitFor(
        () => !player.state.playing && !player.state.buffering,
        'pause and buffering must settle before interacting with controls',
      );
      for (
        var attempt = 0;
        attempt < 3 && find.byTooltip('全屏').hitTestable().evaluate().isEmpty;
        attempt++
      ) {
        await tester.tap(find.byType(Video));
        await tester.pump(const Duration(milliseconds: 250));
      }
      await waitFor(
        () => find.byTooltip('全屏').hitTestable().evaluate().isNotEmpty,
        'fullscreen control must be visible before tapping',
      );
      await tester.tap(find.byTooltip('全屏').hitTestable());
      await tester.pump();
      expect(fullscreen, isTrue);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byTooltip('退出全屏').hitTestable());
      await tester.pump();
      // Build a real rclone-crypt object whose MP4 index is at the tail.
      final sodium = await SodiumInit.init();
      final keyBytes = Uint8List.fromList(List.generate(32, (i) => i + 1));
      final nonce = Uint8List.fromList(List.generate(24, (i) => i));
      final key = sodium.secureCopy(keyBytes);
      final plain = await file.readAsBytes();
      final encrypted = BytesBuilder()
        ..add(ascii.encode('RCLONE\u0000\u0000'))
        ..add(nonce);
      for (var start = 0; start < plain.length; start += 65536) {
        encrypted.add(
          sodium.crypto.secretBox.easy(
            message: Uint8List.sublistView(
              plain,
              start,
              min(start + 65536, plain.length),
            ),
            nonce: rcloneNonceForBlock(nonce, start ~/ 65536),
            key: key,
          ),
        );
      }
      key.dispose();
      final cipher = encrypted.takeBytes();
      final cloud = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final ranges = <String>[];
      cloud.listen((request) async {
        final range = request.headers.value('range')!;
        ranges.add(range);
        final values = range.substring(6).split('-').map(int.parse).toList();
        request.response.statusCode = 206;
        request.response.headers.set(
          'content-range',
          'bytes ${values[0]}-${values[1]}/${cipher.length}',
        );
        request.response.add(cipher.sublist(values[0], values[1] + 1));
        await request.response.close();
      });
      DirectAccessManifest manifest() => DirectAccessManifest.fromJson({
        'encoding': 'rclone-crypt-v1',
        'url': 'http://127.0.0.1:${cloud.port}/video',
        'headers': {},
        'file_name': 'sample.mp4',
        'content_type': 'video/mp4',
        'plaintext_size': plain.length,
        'ciphertext_size': cipher.length,
        'crypt': {
          'data_key_b64': base64Encode(keyBytes),
          'header_bytes': 32,
          'plaintext_chunk_bytes': 65536,
          'ciphertext_overhead_bytes': 16,
        },
      });
      DirectPlaybackSession? session;
      try {
        session = await tester.runAsync(
          () => DirectPlaybackSession.start(
            manifest: manifest(),
            refresh: () async => manifest(),
          ),
        );
        final probe = HttpClient();
        final clearResponse = await (await probe.getUrl(session!.uri)).close();
        final recovered = await clearResponse.fold<BytesBuilder>(
          BytesBuilder(),
          (out, chunk) => out..add(chunk),
        );
        probe.close(force: true);
        expect(
          recovered.takeBytes(),
          plain,
          reason: 'Loopback must serve original MP4 bytes',
        );
        debugPrint('CRYPT_LOOPBACK_VERIFIED ranges=${ranges.length}');
        await player.open(Media(session.uri.toString()));
        await waitFor(
          () =>
              player.state.duration > Duration.zero &&
              player.state.position > Duration.zero,
          'Encrypted MP4 must decode and start; errors=$playbackErrors',
        );
        await player.pause();
        await player.seek(const Duration(seconds: 5));
        await waitFor(
          () => player.state.position.inMilliseconds >= 4900,
          'Native seek must publish its actual position',
        );
        expect(
          player.state.position.inMilliseconds,
          greaterThanOrEqualTo(4900),
        );
        expect(
          ranges.length,
          lessThan(40),
          reason: 'Crypt blocks should be fetched in bounded groups',
        );
        expect(tester.takeException(), isNull);
        // Exercise the actual screen's seek controller, not just media_kit.
        await player.stop();
        await session.close();
        session = null;
        SharedPreferences.setMockInitialValues({
          'insecure_encrypted_direct_ack': true,
        });
        final database = OfflineDatabase(NativeDatabase.memory());
        final record = VideoRecord(
          id: 'encrypted-screen',
          title: '加密播放回归',
          durationMs: 30000,
          width: 640,
          height: 360,
          sourceMode: 'encrypted',
          sizeBytes: plain.length,
        );
        try {
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                apiProvider.overrideWithValue(
                  _DirectScreenApi(record, manifest),
                ),
                offlineDatabaseProvider.overrideWithValue(database),
                maskCoversProvider.overrideWith((ref) async => false),
              ],
              child: MaterialApp(
                home: PlayerScreen(videoId: record.id, initialVideo: record),
              ),
            ),
          );
          PlayerSurface surface() =>
              tester.widget<PlayerSurface>(find.byType(PlayerSurface));
          await waitFor(
            () =>
                find.byType(PlayerSurface).evaluate().isNotEmpty &&
                !surface().waitingForMedia &&
                !surface().loading &&
                surface().error == null,
            'encrypted screen must render its first frame',
          );
          expect(surface().routeLabel, '直连');
          await surface().player.pause();
          await waitFor(
            () => !surface().player.state.playing,
            'pause before encrypted seek',
          );
          await surface().onSeek!(const Duration(seconds: 17));
          await waitFor(
            () =>
                !surface().seeking &&
                (surface().player.state.position.inMilliseconds - 17000).abs() <
                    1200,
            'encrypted paused seek must settle at target',
          );
          expect(surface().player.state.playing, isFalse);
          await Future.wait([
            surface().onSeek!(const Duration(seconds: 18)),
            surface().onSeek!(const Duration(seconds: 2)),
            surface().onSeek!(const Duration(seconds: 12)),
          ]);
          await waitFor(
            () =>
                !surface().seeking &&
                (surface().player.state.position.inMilliseconds - 12000).abs() <
                    1200,
            'latest encrypted seek must win',
          );
          expect(surface().error, isNull);
          expect(tester.takeException(), isNull);
          debugPrint(
            'ENCRYPTED_PLAYER_SCREEN_SEEK_PASS position=${surface().player.state.position}',
          );
        } finally {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(milliseconds: 200));
          await database.close();
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugPrint(
          "CRYPT_RESULT ranges=${ranges.length} duration=${player.state.duration} position=${player.state.position}",
        );
        await logs.cancel();
        await errors.cancel();
        await player.dispose();
        await session?.close();
        await cloud.close(force: true);
        await file.delete();
      }
    },
    skip: sampleUrl.isEmpty,
  );
  testWidgets(
    'player screen recovers failed GPU output and preserves fullscreen',
    (tester) async {
      final client = HttpClient();
      final response = await (await client.getUrl(
        Uri.parse(sampleUrl),
      )).close();
      final bytes = await response.fold<BytesBuilder>(
        BytesBuilder(),
        (out, chunk) => out..add(chunk),
      );
      client.close(force: true);
      final root = await getTemporaryDirectory();
      final file = File('${root.path}/screen-smoke.mp4');
      await file.writeAsBytes(bytes.takeBytes());
      final database = OfflineDatabase();
      const video = VideoRecord(
        id: 'screen-smoke',
        title: '55589-长文件名播放器布局与画面恢复验证.mp4',
        durationMs: 8000,
        width: 640,
        height: 360,
      );
      await database.saveDownload(
        OfflineEntriesCompanion.insert(
          videoId: video.id,
          title: video.title,
          localPath: file.path,
          status: const Value('completed'),
        ),
      );
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiProvider.overrideWithValue(
                ImageFindApi(const FlutterSecureStorage()),
              ),
              offlineDatabaseProvider.overrideWithValue(database),
            ],
            child: const MaterialApp(
              home: PlayerScreen(videoId: 'screen-smoke', initialVideo: video),
            ),
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 45));
        PlayerSurface? surface;
        while (DateTime.now().isBefore(deadline)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
          final elements = find.byType(PlayerSurface).evaluate();
          if (elements.isNotEmpty) {
            surface = elements.first.widget as PlayerSurface;
            if (surface.player.state.position > Duration.zero &&
                surface.error == null)
              break;
          }
        }
        expect(surface, isNotNull);
        expect(surface!.player.state.position, greaterThan(Duration.zero));
        expect(surface.error, isNull);
        await surface.player.pause();
        expect(
          (await surface.controller.platform.future).configuration.vo,
          'mediacodec_embed',
          reason:
              'Known failing EGL output must automatically recover to Surface output on this emulator',
        );
        debugPrint('PLAYER_SCREEN_FRAME_READY');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(seconds: 8)),
        );
        surface.onFullscreen();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 400)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<PlayerSurface>(find.byType(PlayerSurface)).fullscreen,
          isTrue,
        );
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<PlayerSurface>(find.byType(PlayerSurface)).fullscreen,
          isFalse,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 200));
        await database.close();
        if (await file.exists()) await file.delete();
      }
    },
    skip: sampleUrl.isEmpty,
  );
}
