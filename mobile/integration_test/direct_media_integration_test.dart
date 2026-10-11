import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/direct_media.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sodium_libs/sodium_libs.dart';

Future<Uint8List> _rcloneFile(Uint8List plain, Uint8List key) async {
  final sodium = await SodiumInit.init();
  final nonce = Uint8List.fromList(
    List<int>.generate(24, (index) => index + 1),
  );
  final output = BytesBuilder(copy: false)
    ..add(ascii.encode('RCLONE\u0000\u0000'))
    ..add(nonce);
  final secureKey = sodium.secureCopy(key);
  try {
    for (var offset = 0, block = 0; offset < plain.length; block++) {
      final end = min(plain.length, offset + 65536);
      output.add(
        sodium.crypto.secretBox.easy(
          message: Uint8List.sublistView(plain, offset, end),
          nonce: rcloneNonceForBlock(nonce, block),
          key: secureKey,
        ),
      );
      offset = end;
    }
  } finally {
    secureKey.dispose();
  }
  return output.takeBytes();
}

Future<({HttpServer server, Uri uri, List<String?> cookies})> _serve(
  Uint8List bytes,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final cookies = <String?>[];
  unawaited(() async {
    await for (final request in server) {
      cookies.add(request.headers.value(HttpHeaders.cookieHeader));
      final range = request.headers.value(HttpHeaders.rangeHeader)!;
      final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
      final start = int.parse(match.group(1)!);
      final requestedEnd = int.parse(match.group(2)!);
      if (start >= bytes.length) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        await request.response.close();
        continue;
      }
      final end = min(bytes.length - 1, requestedEnd);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${bytes.length}',
        )
        ..add(Uint8List.sublistView(bytes, start, end + 1));
      await request.response.close();
    }
  }());
  return (
    server: server,
    uri: Uri.parse('http://127.0.0.1:${server.port}/object'),
    cookies: cookies,
  );
}

DirectAccessManifest _manifest(Uri uri, Uint8List key, int plain, int cipher) {
  return DirectAccessManifest.fromJson({
    'encoding': 'rclone-crypt-v1',
    'url': uri.toString(),
    'headers': {'Referer': 'https://provider.example/'},
    'file_name': 'fixture.bin',
    'content_type': 'application/octet-stream',
    'plaintext_size': plain,
    'ciphertext_size': cipher,
    'crypt': {
      'data_key_b64': base64Encode(key),
      'header_bytes': 32,
      'plaintext_chunk_bytes': 65536,
      'ciphertext_overhead_bytes': 16,
    },
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('rclone decryptor reads first, cross-block and tail ranges', (
    _,
  ) async {
    final key = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final plain = Uint8List.fromList(
      List<int>.generate(65536 * 2 + 37, (index) => index % 251),
    );
    final cipher = await _rcloneFile(plain, key);
    final fixture = await _serve(cipher);
    final manifest = _manifest(fixture.uri, key, plain.length, cipher.length);
    final reader = DirectCloudReader(manifest, () async => manifest);
    final decryptor = await RcloneRangeDecryptor.create(reader);
    try {
      expect(await decryptor.read(0, 63), plain.sublist(0, 64));
      expect(await decryptor.read(65520, 65570), plain.sublist(65520, 65571));
      expect(
        await decryptor.read(plain.length - 37, plain.length - 1),
        plain.sublist(plain.length - 37),
      );
      expect(fixture.cookies.whereType<String>(), isEmpty);
    } finally {
      decryptor.close();
      await fixture.server.close(force: true);
    }
  });

  testWidgets('rclone decryptor rejects a damaged authentication tag', (
    _,
  ) async {
    final key = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final plain = Uint8List.fromList(List<int>.generate(128, (index) => index));
    final cipher = await _rcloneFile(plain, key);
    cipher[32] ^= 0x80;
    final fixture = await _serve(cipher);
    final manifest = _manifest(fixture.uri, key, plain.length, cipher.length);
    final reader = DirectCloudReader(manifest, () async => manifest);
    final decryptor = await RcloneRangeDecryptor.create(reader);
    try {
      await expectLater(
        decryptor.read(0, plain.length - 1),
        throwsA(isA<DirectMediaException>()),
      );
    } finally {
      decryptor.close();
      await fixture.server.close(force: true);
    }
  });

  testWidgets('rclone decryptor rejects a wrong key and truncated block', (
    _,
  ) async {
    final key = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final plain = Uint8List.fromList(
      List<int>.generate(65536 + 19, (index) => index % 239),
    );
    final cipher = await _rcloneFile(plain, key);

    final wrongKeyFixture = await _serve(cipher);
    final wrongKey = Uint8List.fromList(
      List<int>.generate(32, (index) => index + 1),
    );
    final wrongManifest = _manifest(
      wrongKeyFixture.uri,
      wrongKey,
      plain.length,
      cipher.length,
    );
    final wrongReader = DirectCloudReader(
      wrongManifest,
      () async => wrongManifest,
    );
    final wrongDecryptor = await RcloneRangeDecryptor.create(wrongReader);
    try {
      await expectLater(
        wrongDecryptor.read(0, 31),
        throwsA(isA<DirectMediaException>()),
      );
    } finally {
      wrongDecryptor.close();
      await wrongKeyFixture.server.close(force: true);
    }

    final truncated = Uint8List.sublistView(cipher, 0, cipher.length - 1);
    final truncatedFixture = await _serve(truncated);
    final truncatedManifest = _manifest(
      truncatedFixture.uri,
      Uint8List.fromList(key),
      plain.length,
      cipher.length,
    );
    final truncatedReader = DirectCloudReader(
      truncatedManifest,
      () async => truncatedManifest,
    );
    final truncatedDecryptor = await RcloneRangeDecryptor.create(
      truncatedReader,
    );
    try {
      await expectLater(
        truncatedDecryptor.read(plain.length - 19, plain.length - 1),
        throwsA(isA<DirectMediaException>()),
      );
    } finally {
      truncatedDecryptor.close();
      await truncatedFixture.server.close(force: true);
    }
  });

  testWidgets('encrypted download resumes from the last complete block', (
    _,
  ) async {
    final key = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final plain = Uint8List.fromList(
      List<int>.generate(65536 * 2 + 97, (index) => index % 233),
    );
    final cipher = await _rcloneFile(plain, key);
    final fixture = await _serve(cipher);
    final manifest = _manifest(fixture.uri, key, plain.length, cipher.length);
    final directory = await Directory.systemTemp.createTemp(
      'imagefind-direct-',
    );
    final partial = File(
      '${directory.path}${Platform.pathSeparator}video.part',
    );
    await partial.writeAsBytes(plain.sublist(0, 65536 + 13), flush: true);
    try {
      await downloadDirectMedia(
        manifest: manifest,
        refresh: () async => manifest,
        partialPath: partial.path,
        offset: await partial.length(),
      );
      expect(await partial.readAsBytes(), plain);
    } finally {
      await fixture.server.close(force: true);
      await directory.delete(recursive: true);
    }
  });
}
