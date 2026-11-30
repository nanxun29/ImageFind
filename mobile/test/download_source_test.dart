import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/download_validation.dart';
import 'package:imagefind_mobile/src/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);
  for (final changed in [false, true]) {
    test(
      'proxy resume ${changed ? 'restarts changed version' : 'appends same version'}',
      () async {
        final root = await Directory.systemTemp.createTemp('proxy-version-');
        addTearDown(() => root.delete(recursive: true));
        final partial = File('${root.path}/v.part');
        await partial.writeAsBytes(List.filled(8, 1));
        await checkpointDownloadSource(partial.path, {
          'video': 'v',
          'length': 16,
          'etag': '"a"',
          'modified': null,
        });
        final source = List.filled(16, changed ? 2 : 1);
        final requests = <String?>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          final range = request.headers.value('range');
          requests.add(range);
          final offset = range == null
              ? 0
              : int.parse(range.substring(6).split('-').first);
          request.response.statusCode = offset == 0 ? 200 : 206;
          request.response.headers.set('etag', changed ? '"b"' : '"a"');
          request.response.contentLength = 16 - offset;
          if (offset > 0)
            request.response.headers.set(
              'content-range',
              'bytes $offset-15/16',
            );
          request.response.add(source.sublist(offset));
          await request.response.close();
        });
        final api = ImageFindApi(const FlutterSecureStorage())
          ..debugConfigure('http://127.0.0.1:${server.port}');
        var transferred = 0;
        await api.downloadVideoToFile(
          video: const VideoRecord(id: 'v', title: 'v', durationMs: 0),
          partialPath: partial.path,
          offset: 8,
          proxy: true,
          onPayloadBytes: (bytes) => transferred += bytes,
        );
        expect(transferred, changed ? 16 : 8);
        expect(await partial.readAsBytes(), source);
        expect(requests, changed ? ['bytes=8-', null] : ['bytes=8-']);
      },
    );
  }
  test('wrong Content-Range is rejected without corrupting partial', () async {
    final root = await Directory.systemTemp.createTemp('bad-range-');
    addTearDown(() => root.delete(recursive: true));
    final partial = File('${root.path}/v.part');
    await partial.writeAsBytes([1, 2, 3, 4]);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.statusCode = 206;
      request.response.headers.set('content-range', 'bytes 0-3/8');
      request.response.contentLength = 4;
      request.response.add([9, 9, 9, 9]);
      await request.response.close();
    });
    final api = ImageFindApi(const FlutterSecureStorage())
      ..debugConfigure('http://127.0.0.1:${server.port}');
    await expectLater(
      api.downloadVideoToFile(
        video: const VideoRecord(id: 'v', title: 'v', durationMs: 0),
        partialPath: partial.path,
        offset: 4,
        proxy: true,
      ),
      throwsA(isA<ApiException>()),
    );
    expect(await partial.readAsBytes(), [1, 2, 3, 4]);
  });
  test(
    'proxy resumes an arbitrary byte offset without shifting content',
    () async {
      final root = await Directory.systemTemp.createTemp('unaligned-range-');
      addTearDown(() => root.delete(recursive: true));
      final source = List.generate(32768, (i) => i % 251);
      const offset = 1003;
      final partial = File('${root.path}/v.part');
      await partial.writeAsBytes(source.sublist(0, offset));
      await checkpointDownloadSource(partial.path, {
        'video': 'v',
        'length': source.length,
        'etag': '"stable"',
        'modified': null,
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.headers.value('range'), 'bytes=$offset-');
        request.response.statusCode = 206;
        request.response.headers.set('etag', '"stable"');
        request.response.headers.set(
          'content-range',
          'bytes $offset-${source.length - 1}/${source.length}',
        );
        request.response.contentLength = source.length - offset;
        request.response.add(source.sublist(offset));
        await request.response.close();
      });
      final api = ImageFindApi(const FlutterSecureStorage())
        ..debugConfigure('http://127.0.0.1:${server.port}');
      await api.downloadVideoToFile(
        video: const VideoRecord(id: 'v', title: 'v', durationMs: 0),
        partialPath: partial.path,
        offset: offset,
        proxy: true,
      );
      expect(await partial.readAsBytes(), source);
    },
  );
}
