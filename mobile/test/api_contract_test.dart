import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/direct_media.dart';
import 'package:imagefind_mobile/src/models.dart';

void main() {
  test('resume plan skips received chunks and keeps the short final chunk', () {
    final chunks = pendingUploadChunks(
      sizeBytes: 10,
      chunkSize: 4,
      received: {1},
    );

    expect(chunks.map((item) => item.index), [0, 2]);
    expect(chunks.map((item) => item.offset), [0, 8]);
    expect(chunks.map((item) => item.length), [4, 2]);
  });

  test('SSE decoder ignores keep-alives and accepts split packets', () async {
    final bytes = Stream<List<int>>.fromIterable([
      utf8.encode(': keep-alive\n\ndata: {"type":"upload"'),
      utf8.encode(',"id":"42"}\n\n'),
    ]);

    final events = await decodeServerEvents(bytes).toList();

    expect(events, [
      {'type': 'upload', 'id': '42'},
    ]);
  });

  test('video payload keeps the dedicated download endpoint', () {
    final video = VideoRecord.fromJson({
      'id': 'video-1',
      'title': '片段',
      'duration_ms': 1000,
      'download_url': '/api/v1/videos/video-1/download',
    });

    expect(video.downloadUrl, '/api/v1/videos/video-1/download');
  });

  test('rclone nonce increments as a little-endian counter', () {
    final initial = Uint8List(24)
      ..[0] = 0xff
      ..[1] = 0xfe;

    final nonce = rcloneNonceForBlock(initial, 2);

    expect(nonce[0], 1);
    expect(nonce[1], 0xff);
    expect(initial[0], 0xff, reason: 'the file header nonce stays immutable');
  });

  test('direct manifest rejects incompatible rclone framing', () {
    expect(
      () => DirectAccessManifest.fromJson({
        'encoding': 'rclone-crypt-v1',
        'url': 'https://provider.example/movie',
        'file_name': 'movie.mp4',
        'content_type': 'video/mp4',
        'plaintext_size': 100,
        'ciphertext_size': 149,
        'crypt': {
          'data_key_b64': base64Encode(Uint8List(32)),
          'header_bytes': 32,
          'plaintext_chunk_bytes': 1024,
          'ciphertext_overhead_bytes': 16,
        },
      }),
      throwsFormatException,
    );
  });

  test(
    'direct control falls back to POST exactly once after GET 405',
    () async {
      var getCalls = 0;
      var postCalls = 0;
      final payload = await requestDirectAccessWithCompatibility(
        getRequest: () async {
          getCalls++;
          throw const ApiException('method not allowed', statusCode: 405);
        },
        postRequest: () async {
          postCalls++;
          return {'encoding': 'identity'};
        },
      );

      expect(payload['encoding'], 'identity');
      expect(getCalls, 1);
      expect(postCalls, 1);
    },
  );

  test('direct control does not POST after a non-405 GET failure', () async {
    var postCalls = 0;
    await expectLater(
      requestDirectAccessWithCompatibility(
        getRequest: () async =>
            throw const ApiException('unauthorized', statusCode: 401),
        postRequest: () async {
          postCalls++;
          return {};
        },
      ),
      throwsA(isA<ApiException>()),
    );
    expect(postCalls, 0);
  });
}
