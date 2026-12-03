import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/file_preview.dart';

void main() {
  test(
    'decoder ranges are bounded, token scoped and capped across requests',
    () async {
      final reads = <({int start, int length})>[];
      final server = PreviewRangeServer(100 * 1024 * 1024, (
        start,
        length,
      ) async {
        reads.add((start: start, length: length));
        return Uint8List(length);
      });
      final url = await server.start();
      final client = HttpClient();
      try {
        final wrong = await (await client.getUrl(
          Uri.parse(url).replace(path: '/wrong'),
        )).close();
        expect(wrong.statusCode, 404);
        await wrong.drain<void>();
        expect(reads, isEmpty);
        for (var i = 0; i < 8; i++) {
          final request = await client.getUrl(Uri.parse(url));
          request.headers.set('Range', 'bytes=${i * previewChunk}-');
          final response = await request.close();
          expect(response.statusCode, 206);
          expect(response.contentLength, previewChunk);
          await response.drain<void>();
        }
        final response = await (await client.getUrl(Uri.parse(url))).close();
        expect(response.statusCode, 416);
        await response.drain<void>();
        expect(reads.length, 8);
        expect(server.consumed, previewBudget);
        expect(reads.every((r) => r.length <= previewChunk), true);
      } finally {
        client.close(force: true);
        await server.close();
      }
    },
  );
  test('invalid decoder range is rejected before reading', () async {
    var called = false;
    final server = PreviewRangeServer(1024, (start, length) async {
      called = true;
      return Uint8List(length);
    });
    final url = await server.start(), client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set('Range', 'bytes=5000-');
      final response = await request.close();
      expect(response.statusCode, 416);
      await response.drain<void>();
      expect(called, false);
    } finally {
      client.close(force: true);
      await server.close();
    }
  });
}
