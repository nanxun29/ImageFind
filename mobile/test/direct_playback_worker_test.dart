import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium.dart' as native;
import 'package:sodium/sodium_sumo.dart' show SodiumSumo;
import 'package:sodium_libs/sodium_libs.dart';
import 'package:imagefind_mobile/src/direct_media.dart';

class _TestSodium extends SodiumPlatform {
  @override
  Future<SodiumSumo> loadSodiumSumo() => throw UnimplementedError();
  @override
  Future<Sodium> loadSodium() => native.SodiumInit.init(
    () => DynamicLibrary.open(
      Platform.environment['IMAGEFIND_TEST_SODIUM_LIBRARY'] ??
          'libsodium.so.23',
    ),
  );
}

void main() {
  test(
    'isolated playback decrypts seek ranges, refreshes on UI isolate, and closes',
    () async {
      SodiumPlatform.instance = _TestSodium();
      final sodium = await SodiumInit.init();
      final keyBytes = Uint8List.fromList(List.generate(32, (i) => i));
      final key = sodium.secureCopy(keyBytes);
      addTearDown(key.dispose);
      final nonce = Uint8List(24);
      final plain = Uint8List.fromList(
        List.generate(64 * 65536 + 37, (i) => i % 251),
      );
      final cipher = BytesBuilder()
        ..add(ascii.encode('RCLONE\x00\x00'))
        ..add(nonce);
      for (var start = 0; start < plain.length; start += 65536) {
        cipher.add(
          sodium.crypto.secretBox.easy(
            message: Uint8List.sublistView(
              plain,
              start,
              (start + 65536).clamp(0, plain.length),
            ),
            nonce: rcloneNonceForBlock(nonce, start ~/ 65536),
            key: key,
          ),
        );
      }
      final bytes = cipher.takeBytes();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      var delayOld = false;
      final oldStarted = Completer<void>(), releaseOld = Completer<void>();
      addTearDown(() {
        if (!releaseOld.isCompleted) releaseOld.complete();
      });
      server.listen((request) async {
        try {
          final range = request.headers.value('range')!;
          requests.add(range);
          if (request.uri.path == '/expired' && range != 'bytes=0-31') {
            request.response.statusCode = 403;
          } else {
            final parts = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
            final start = int.parse(parts[1]!), end = int.parse(parts[2]!);
            if (delayOld && start == 32 + 8 * 65552) {
              if (!oldStarted.isCompleted) oldStarted.complete();
              await releaseOld.future;
            }
            request.response.statusCode = 206;
            request.response.headers.set(
              'content-range',
              'bytes $start-$end/${bytes.length}',
            );
            request.response.add(Uint8List.sublistView(bytes, start, end + 1));
          }
          await request.response.close();
        } on HttpException {
          // Expected when a seek closes a response before its declared length.
        } on SocketException {
          // The obsolete client deliberately disconnects.
        }
      });
      DirectAccessManifest manifest(String path) => DirectAccessManifest(
        encoding: 'rclone-crypt',
        url: 'http://127.0.0.1:${server.port}/$path',
        headers: const {},
        fileName: 'long.mp4',
        contentType: 'video/mp4',
        plaintextSize: plain.length,
        ciphertextSize: bytes.length,
        crypt: RcloneCryptParameters(
          dataKey: Uint8List.fromList(keyBytes),
          headerBytes: 32,
          plaintextChunkBytes: 65536,
          ciphertextOverheadBytes: 16,
        ),
      );
      var refreshes = 0;
      final session = await DirectPlaybackSession.start(
        manifest: manifest('expired'),
        refresh: () async {
          refreshes++;
          return manifest('valid');
        },
      );
      addTearDown(session.close);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<List<int>> read(String range) async {
        final request = await client.getUrl(session.uri);
        request.headers.set('range', range);
        final response = await request.close();
        expect(response.statusCode, 206);
        return response.fold<List<int>>(
          [],
          (result, chunk) => result..addAll(chunk),
        );
      }

      final results = await Future.wait([
        read('bytes=20-70000'),
        read('bytes=-37'),
      ]);
      expect(results[0], plain.sublist(20, 70001));
      expect(results[1], plain.sublist(plain.length - 37));
      expect(refreshes, 1);
      expect(requests.length, lessThan(10));
      delayOld = true;
      final obsolete = read(
        'bytes=${8 * 65536}-${9 * 65536}',
      ).then((_) => false, onError: (Object _) => true);
      await oldStarted.future.timeout(const Duration(seconds: 5));
      await session.beginSeek();
      delayOld = false;
      final target = await read(
        'bytes=${16 * 65536}-${17 * 65536}',
      ).timeout(const Duration(seconds: 5));
      expect(target, plain.sublist(16 * 65536, 17 * 65536 + 1));
      expect(await obsolete.timeout(const Duration(seconds: 3)), true);
      final stats = await session.diagnostics();
      expect(stats['generation'], 1);
      expect(stats['cancelled_requests'], greaterThanOrEqualTo(1));
      expect(stats['peak_reads'], lessThanOrEqualTo(2));
      releaseOld.complete();

      await session.close();
      await session.close();
      final fresh = HttpClient();
      addTearDown(() => fresh.close(force: true));
      await expectLater(
        fresh.getUrl(session.uri).then((request) => request.close()),
        throwsA(anyOf(isA<SocketException>(), isA<HttpException>())),
      );
    },
  );
}
