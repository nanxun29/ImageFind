import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/direct_media.dart';

DirectAccessManifest _manifest(Uri uri, int size) {
  return DirectAccessManifest.fromJson({
    'encoding': 'identity',
    'url': uri.toString(),
    'headers': {'Referer': 'https://provider.example/'},
    'file_name': 'fixture.bin',
    'content_type': 'application/octet-stream',
    'plaintext_size': size,
    'ciphertext_size': size,
  });
}

void main() {
  for (final invalidRange in [false, true]) {
    test(
      'cloud reader refreshes once (invalid range: $invalidRange)',
      () async {
        final bytes = Uint8List.fromList(
          List<int>.generate(64, (index) => index),
        );
        var currentRequests = 0;
        var refreshedRequests = 0;
        String? receivedCookie;
        final current = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final refreshed = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        unawaited(() async {
          await for (final request in current) {
            currentRequests++;
            if (invalidRange) {
              request.response
                ..statusCode = HttpStatus.partialContent
                ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-7/64')
                ..add(bytes.sublist(0, 8));
            } else {
              request.response.statusCode = HttpStatus.forbidden;
            }
            await request.response.close();
          }
        }());
        unawaited(() async {
          await for (final request in refreshed) {
            refreshedRequests++;
            receivedCookie = request.headers.value(HttpHeaders.cookieHeader);
            expect(
              request.headers.value(HttpHeaders.rangeHeader),
              'bytes=4-11',
            );
            request.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(HttpHeaders.contentRangeHeader, 'Bytes 4-11/64')
              ..add(Uint8List.sublistView(bytes, 4, 12));
            await request.response.close();
          }
        }());
        final initial = _manifest(
          Uri.parse('http://127.0.0.1:${current.port}/expired'),
          bytes.length,
        );
        final renewed = _manifest(
          Uri.parse('http://127.0.0.1:${refreshed.port}/fresh'),
          bytes.length,
        );
        var refreshes = 0;
        final reader = DirectCloudReader(initial, () async {
          refreshes++;
          return renewed;
        });
        try {
          expect(await reader.read(4, 11), bytes.sublist(4, 12));
          expect(currentRequests, 1);
          expect(refreshedRequests, 1);
          expect(refreshes, 1);
          expect(receivedCookie, isNull);
        } finally {
          reader.close();
          await current.close(force: true);
          await refreshed.close(force: true);
        }
      },
    );
  }

  test('cloud reader accepts HTTP 200 only for a complete object', () async {
    final bytes = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(() async {
      await for (final request in server) {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(bytes);
        await request.response.close();
      }
    }());
    final manifest = _manifest(
      Uri.parse('http://127.0.0.1:${server.port}/object'),
      bytes.length,
    );
    final reader = DirectCloudReader(manifest, () async => manifest);
    try {
      expect(await reader.read(0, bytes.length - 1), bytes);
      await expectLater(
        reader.read(0, 7),
        throwsA(isA<DirectMediaException>()),
      );
    } finally {
      reader.close();
      await server.close(force: true);
    }
  });
}
