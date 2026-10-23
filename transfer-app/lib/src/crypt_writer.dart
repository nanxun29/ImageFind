import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:sodium_libs/sodium_libs.dart';
import 'direct_media.dart';
import 'upload_api.dart';

int encryptedSize(int size) => 32 + size + ((size + 65535) ~/ 65536) * 16;

/// Durable ciphertext is committed only after the entire source was hashed and encrypted.
/// Re-reading on resume uses the original nonce, never a different stream at the same offsets.
Future<String> encryptVideo({
  required File source,
  required File output,
  required String expectedPlainSha,
  required Uint8List keyBytes,
  required Uint8List nonce,
  required UploadCancellationToken token,
  required void Function(int, int) progress,
}) async {
  final sodium = await SodiumInit.init();
  final key = sodium.secureCopy(keyBytes);
  keyBytes.fillRange(0, keyBytes.length, 0);
  final before = await source.stat();
  final input = await source.open();
  final temp = File('${output.path}.writing');
  final writer = await temp.open(mode: FileMode.write);
  final plainDigest = _DigestSink();
  final plainHash = sha256.startChunkedConversion(plainDigest);
  final cipherDigest = _DigestSink();
  final cipherHash = sha256.startChunkedConversion(cipherDigest);
  try {
    final header = Uint8List.fromList([
      ...ascii.encode('RCLONE\u0000\u0000'),
      ...nonce,
    ]);
    await writer.writeFrom(header);
    cipherHash.add(header);
    var done = 0, block = 0;
    while (done < before.size) {
      if (token.isCancelled) throw const UploadPaused();
      final bytes = await input.read(min(65536, before.size - done));
      if (bytes.isEmpty) throw StateError('源视频在读取期间发生变化');
      plainHash.add(bytes);
      final encrypted = sodium.crypto.secretBox.easy(
        message: bytes,
        nonce: rcloneNonceForBlock(nonce, block++),
        key: key,
      );
      await writer.writeFrom(encrypted);
      cipherHash.add(encrypted);
      done += bytes.length;
      progress(done, before.size);
    }
    if ((await input.read(1)).isNotEmpty) throw StateError('源视频在读取期间发生变化');
    plainHash.close();
    cipherHash.close();
    final after = await source.stat();
    if (plainDigest.value.toString() != expectedPlainSha ||
        after.size != before.size ||
        after.modified != before.modified)
      throw StateError('源视频已变化，请重新选择');
    await writer.flush();
  } finally {
    await input.close();
    await writer.close();
    key.dispose();
  }
  if (token.isCancelled) throw const UploadPaused();
  await temp.rename(output.path);
  return cipherDigest.value.toString();
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
