import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium.dart' as ffi;
import 'package:sodium/sodium_sumo.dart' show SodiumSumo;
import 'package:sodium_libs/sodium_libs.dart';
import 'package:imagefind_transfer/src/crypt_writer.dart';
import 'package:imagefind_transfer/src/direct_media.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class TestSodium extends SodiumPlatform {
  @override
  Future<Sodium> loadSodium() => ffi.SodiumInit.init(
    () => DynamicLibrary.open(
      Platform.environment['IMAGEFIND_TEST_SODIUM_LIBRARY'] ??
          (Platform.isWindows
              ? 'libsodium.dll'
              : Platform.isMacOS
              ? 'libsodium.dylib'
              : 'libsodium.so.23'),
    ),
  );
  @override
  Future<SodiumSumo> loadSodiumSumo() => throw UnimplementedError();
}

void main() {
  setUpAll(() {
    SodiumPlatform.instance = TestSodium();
  });
  for (final length in [1, 65536, 65537, 131079]) {
    test('rclone file round trip at $length bytes', () async {
      final temp = await Directory.systemTemp.createTemp('transfer-crypt-');
      addTearDown(() => temp.delete(recursive: true));
      final plain = Uint8List.fromList(List.generate(length, (i) => i % 251));
      final source = await File('${temp.path}/video.mp4').writeAsBytes(plain);
      final output = File('${temp.path}/cipher');
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final nonce = Uint8List.fromList(List.generate(24, (i) => 255 - i));
      final result = await encryptVideo(
        source: source,
        output: output,
        expectedPlainSha: sha256.convert(plain).toString(),
        keyBytes: Uint8List.fromList(key),
        nonce: nonce,
        token: UploadCancellationToken(),
        progress: (_, _) {},
      );
      final cipher = await output.readAsBytes();
      expect(cipher.length, encryptedSize(length));
      expect(result, sha256.convert(cipher).toString());
      expect(ascii.decode(cipher.sublist(0, 8)), 'RCLONE\u0000\u0000');
      expect(cipher.sublist(8, 32), nonce);
      final sodium = await SodiumInit.init(), restored = <int>[];
      final secure = sodium.secureCopy(key);
      try {
        for (var index = 0, offset = 32; offset < cipher.length; index++) {
          final end = (offset + 65552).clamp(0, cipher.length);
          restored.addAll(
            sodium.crypto.secretBox.openEasy(
              cipherText: Uint8List.fromList(cipher.sublist(offset, end)),
              nonce: rcloneNonceForBlock(nonce, index),
              key: secure,
            ),
          );
          offset = end;
        }
        expect(restored, plain);
      } finally {
        secure.dispose();
      }
    });
  }
  test('source mismatch cannot commit ciphertext', () async {
    final temp = await Directory.systemTemp.createTemp('transfer-mismatch-');
    addTearDown(() => temp.delete(recursive: true));
    final source = await File(
      '${temp.path}/video.mp4',
    ).writeAsString('changed');
    final output = File('${temp.path}/cipher');
    await expectLater(
      encryptVideo(
        source: source,
        output: output,
        expectedPlainSha: '0' * 64,
        keyBytes: Uint8List(32),
        nonce: Uint8List(24),
        token: UploadCancellationToken(),
        progress: (_, _) {},
      ),
      throwsStateError,
    );
    expect(await output.exists(), false);
  });
  test('pause cannot commit a partial ciphertext', () async {
    final temp = await Directory.systemTemp.createTemp('transfer-pause-');
    addTearDown(() => temp.delete(recursive: true));
    final data = Uint8List(131072);
    final source = await File('${temp.path}/video.mp4').writeAsBytes(data);
    final output = File('${temp.path}/cipher');
    final token = UploadCancellationToken();
    await expectLater(
      encryptVideo(
        source: source,
        output: output,
        expectedPlainSha: sha256.convert(data).toString(),
        keyBytes: Uint8List(32),
        nonce: Uint8List(24),
        token: token,
        progress: (_, _) => token.cancel(),
      ),
      throwsA(isA<UploadPaused>()),
    );
    expect(await output.exists(), false);
  });
}
