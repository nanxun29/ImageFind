import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:imagefind_transfer/src/file_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  test('paths reject traversal and numeric dates sort chronologically', () {
    expect(() => childPath('/safe', '../bad'), throwsFormatException);
    expect(() => cleanRemotePath('/safe/../bad'), throwsFormatException);
    expect(
      fileModified({'modified': 99}),
      lessThan(fileModified({'modified': 100})),
    );
    expect(fileKind('扫描.HEIC'), 'image');
    expect(fileKind('notes.txt'), 'file');
  });
  test('editing a connection cannot retarget an existing task', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final old = FileConnection({
      'id': 'dav',
      'type': 'webdav',
      'url': 'https://one.example/dav/',
      'username': 'a',
    });
    await FileConnection({
      ...old.data,
      'url': 'https://two.example/dav/',
    }).save({});
    await expectLater(
      providerForLocation({
        'connection_id': old.id,
        'connection_identity': old.identity,
      }),
      throwsStateError,
    );
  });
  test('WebDAV streams ordinary files and sends non-overwriting moves', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final files = <String, List<int>>{'/dav/说明.txt': utf8.encode('hello 中文')};
    var overwrite = '';
    server.listen((request) async {
      final path = Uri.decodeComponent(request.uri.path);
      switch (request.method) {
        case 'PROPFIND':
          request.response.headers.contentType = ContentType(
            'application',
            'xml',
          );
          request.response.statusCode = 207;
          request.response.write(
            '<d:multistatus xmlns:d="DAV:"><d:response>'
            '<d:href>/dav/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/>'
            '</d:resourcetype></d:prop></d:propstat></d:response>'
            '${files.entries.map((e) => '<d:response><d:href>${Uri(path: e.key).toString()}</d:href>'
                '<d:propstat><d:prop><d:resourcetype/><d:getcontentlength>${e.value.length}'
                '</d:getcontentlength></d:prop></d:propstat></d:response>').join()}'
            '</d:multistatus>',
          );
        case 'GET':
          request.response.add(files[path]!);
        case 'PUT':
          files[path] = await request.fold<List<int>>(
            [],
            (a, b) => a..addAll(b),
          );
        case 'MOVE':
          overwrite = request.headers.value('Overwrite') ?? '';
          files[Uri.parse(request.headers.value('Destination')!).path] = files
              .remove(path)!;
        case 'DELETE':
          files.remove(path);
      }
      await request.response.close();
    });
    final provider = WebDavProvider(
      FileConnection({
        'id': 'test',
        'type': 'webdav',
        'url': 'http://127.0.0.1:${server.port}/dav/',
      }),
      {},
    );
    try {
      final rows = await provider.list('/');
      expect(rows.single['name'], '说明.txt');
      expect(rows.single['kind'], 'file');
      expect(
        await provider.read('/说明.txt').expand((v) => v).toList(),
        files['/dav/说明.txt'],
      );
      await provider.write('/new.part', Stream.value([1, 2, 3]), 3);
      await provider.rename('/new.part', '/new.bin');
      expect(overwrite, 'F');
      expect(files['/dav/new.bin'], [1, 2, 3]);
      await provider.delete('/new.bin', false);
      expect(files.containsKey('/dav/new.bin'), false);
    } finally {
      provider.close();
      await server.close(force: true);
    }
  });
}
