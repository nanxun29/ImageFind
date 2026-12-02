import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:imagefind_mobile/src/playback_cache.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native background preparation fills reusable temporary ranges', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('预加载回归'))),
    );
    const block = PlaybackRangeCache.blockSize;
    final bytes = Uint8List.fromList(List.generate(block * 3, (i) => i % 251));
    var ranges = 0;
    final cloud = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cloud.listen((request) async {
      try {
        final match = RegExp(
          r'^bytes=(\d+)-(\d+)$',
        ).firstMatch(request.headers.value('range')!);
        final start = int.parse(match![1]!), end = int.parse(match[2]!);
        ranges++;
        await Future<void>.delayed(const Duration(seconds: 1));
        request.response.statusCode = 206;
        request.response.headers
          ..set('Content-Range', 'bytes $start-$end/${bytes.length}')
          ..set('ETag', '"preload-test-v1"');
        request.response.contentLength = end - start + 1;
        request.response.add(bytes.sublist(start, end + 1));
        await request.response.close();
      } catch (_) {}
    });
    final directory = Directory(
      '${(await getTemporaryDirectory()).path}/playback-ranges/background-regression',
    );
    if (await directory.exists()) await directory.delete(recursive: true);
    await directory.create(recursive: true);
    const channel = MethodChannel('imagefind/playback_preload');
    const id = 'native-background-regression';
    try {
      await channel.invokeMethod<void>('start', {
        'id': id,
        'directory': directory.path,
        'url': 'http://127.0.0.1:${cloud.port}/video',
        'headers': <String, String>{},
        'size': bytes.length,
        'limit': bytes.length,
        'wifi': false,
      });
      debugPrint('BACKGROUND_PRELOAD_STARTED');
      final deadline = DateTime.now().add(const Duration(seconds: 35));
      while (DateTime.now().isBefore(deadline)) {
        if (await File('${directory.path}/0.range').exists() &&
            await File('${directory.path}/1.range').exists() &&
            await File('${directory.path}/2.range').exists())
          break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
      }
      expect(ranges, 3);
      final cache = PlaybackRangeCache(directory, bytes.length);
      final restored = await cache.read(
        42,
        block + 100,
        (a, b) async =>
            throw StateError('Prepared bytes must not be fetched again'),
      );
      expect(restored, bytes.sublist(42, block + 101));
      debugPrint('BACKGROUND_PRELOAD_PASS ranges=$ranges cache_reused=true');
    } finally {
      await channel.invokeMethod<void>('cancel', {'id': id});
      await cloud.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
