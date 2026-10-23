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
  Future<Sodium> loadSodium() =>
      native.SodiumInit.init(() => DynamicLibrary.open('libsodium.so.23'));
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
        List.generate(20 * 65536 + 37, (i) => i % 251),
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
      server.listen((request) async {
        final range = request.headers.value('range')!;
        requests.add(range);
        if (request.uri.path == '/expired' && range != 'bytes=0-31') {
          request.response.statusCode = 403;
        } else {
          final parts = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
          final start = int.parse(parts[1]!), end = int.parse(parts[2]!);
          request.response.statusCode = 206;
          request.response.headers.set(
            'content-range',
            'bytes $start-$end/${bytes.length}',
          );
          request.response.add(Uint8List.sublistView(bytes, start, end + 1));
        }
        await request.response.close();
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
      await session.close();
      await session.close();
      final fresh = HttpClient();
      addTearDown(() => fresh.close(force: true));
      await expectLater(
        fresh.getUrl(session.uri),
        throwsA(isA<SocketException>()),
      );
    },
  );
}
