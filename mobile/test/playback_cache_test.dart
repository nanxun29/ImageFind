import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/playback_cache.dart';

void main() {
  test(
    'changed source invalidates prepared bytes of the same length',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'playback-version',
      );
      addTearDown(() => directory.delete(recursive: true));
      final cache = PlaybackRangeCache(directory, 100);
      await cache.validateVersion('"v1"', null, null);
      await cache.read(0, 9, (a, b) async => Uint8List(b - a + 1));
      await cache.validateVersion('"v1"', null, null);
      expect(await File('${directory.path}/0.range').exists(), isTrue);
      await cache.validateVersion('"v2"', null, null);
      expect(await File('${directory.path}/0.range').exists(), isFalse);
      await cache.read(
        0,
        9,
        (a, b) async => Uint8List.fromList(List.filled(b - a + 1, 42)),
      );
      expect(
        await cache.read(0, 9, (a, b) async => throw StateError('cache')),
        List.filled(10, 42),
      );
      await cache.validateVersion(null, null, null);
      expect(await File('${directory.path}/0.range').exists(), isFalse);
    },
  );
  test(
    'overlapping seek ranges reuse prepared bytes and repair incomplete blocks',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'playback-cache-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      const size = 3 * PlaybackRangeCache.blockSize;
      final cache = PlaybackRangeCache(directory, size);
      final reads = <(int, int)>[];
      Future<Uint8List> upstream(int a, int b) async {
        reads.add((a, b));
        return Uint8List.fromList(
          List.generate(b - a + 1, (i) => (a + i) % 251),
        );
      }

      await cache.read(0, 100, upstream);
      final seek = await cache.read(50, 150, upstream);
      expect(reads, hasLength(1));
      expect(seek, List.generate(101, (i) => (50 + i) % 251));
      await File('${directory.path}/0.range').writeAsBytes([1, 2]);
      await cache.read(0, 100, upstream);
      expect(reads, hasLength(2));
    },
  );

  test(
    'the playback HTTP URL serves prepared suffix and head ranges',
    () async {
      var calls = 0;
      final session = await CachedPlaybackStream.start(
        size: 1000,
        contentType: 'video/mp4',
        read: (a, b) async {
          calls++;
          return Uint8List.fromList(
            List.generate(b - a + 1, (i) => (a + i) % 251),
          );
        },
        closeReader: () {},
      );
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await session.close();
      });
      final request = await client.getUrl(session.uri);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=-40');
      final response = await request.close();
      final bytes = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(response.statusCode, 206);
      expect(
        response.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 960-999/1000',
      );
      expect(bytes, List.generate(40, (i) => (960 + i) % 251));
      final head = await client.openUrl('HEAD', session.uri);
      final header = await head.close();
      await header.drain<void>();
      expect(header.contentLength, 1000);
      expect(calls, 1);
    },
  );
}
