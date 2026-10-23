import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/cloud139.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class PayloadAdapter implements HttpClientAdapter {
  final sent = <List<int>>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.uri.host, 'payload.example');
    expect(
      options.headers.keys.map((e) => e.toLowerCase()),
      isNot(contains('authorization')),
    );
    expect(
      options.headers.keys.map((e) => e.toLowerCase()),
      isNot(contains('cookie')),
    );
    final data = <int>[];
    await for (final part in requestStream!) {
      data.addAll(part);
    }
    sent.add(data);
    return ResponseBody.fromString('', 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('nested encrypted targets are reused before the final move', () async {
    final cloud = Cloud139(
      base64Encode(utf8.encode('basic:13900000000:token')),
      apiHost: 'https://personal.yun.139.com/hcy',
    );
    addTearDown(cloud.close);
    final children = <String, List<Map<String, dynamic>>>{};
    final creates = <String>[];
    final moves = <Map>[];
    cloud.control.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final body = jsonDecode(options.data as String) as Map;
          Map<String, dynamic> data = {};
          if (options.path.endsWith('/file/list')) {
            data = {
              'items': children[body['parentFileId']] ?? [],
              'nextPageCursor': '',
            };
          } else if (options.path.endsWith('/file/create')) {
            final parent = body['parentFileId'] as String,
                name = body['name'] as String;
            creates.add('$parent/$name');
            data = {
              'fileId': 'folder-${creates.length}',
              'name': name,
              'type': 'folder',
            };
            children.putIfAbsent(parent, () => []).add(data);
          } else if (options.path.endsWith('/file/batchMove')) {
            moves.add(body);
          } else {
            fail('Unexpected request: ${options.path}');
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'success': true, 'data': data},
            ),
          );
        },
      ),
    );
    // These are server-supplied physical components, including year/month/hash.
    const physical = 'crypt-user/crypt-year/crypt-month/crypt-hash';
    final target = await cloud.directory('root', physical, create: true);
    expect(creates.length, 4);
    expect(await cloud.directory('root', physical, create: true), target);
    expect(creates.length, 4);
    await cloud.move('uploaded-file', target);
    expect(moves.single['toParentFileId'], target);
    expect(moves.single['fileIds'], ['uploaded-file']);
  });

  test(
    'resume after acknowledged part never resends payload or leaks account credentials',
    () async {
      final temp = await Directory.systemTemp.createTemp('cloud139-test-');
      addTearDown(() => temp.delete(recursive: true));
      final file = await File(
        '${temp.path}/cipher',
      ).writeAsBytes([1, 2, 3, 4, 5]);
      final hash = sha256.convert([1, 2, 3, 4, 5]).toString();
      final cloud = Cloud139(
        base64Encode(utf8.encode('basic:13900000000:token')),
        apiHost: 'https://personal.yun.139.com/hcy',
      );
      addTearDown(cloud.close);
      var creates = 0, completes = 0;
      cloud.control.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final body = jsonDecode(options.data as String) as Map;
            expect(options.headers['Authorization'], startsWith('Basic '));
            Map<String, dynamic> data;
            if (options.path.endsWith('/file/create')) {
              creates++;
              expect(body['contentHash'], hash);
              expect(body['size'], 5);
              data = {
                'fileId': 'file',
                'uploadId': 'upload',
                'fileName': 'cipher',
                'partInfos': [
                  {
                    'partNumber': 1,
                    'uploadUrl': 'https://payload.example/part',
                  },
                ],
              };
            } else if (options.path.endsWith('/file/getUploadUrl')) {
              data = {
                'partInfos': [
                  {
                    'partNumber': 1,
                    'uploadUrl': 'https://payload.example/part',
                  },
                ],
              };
            } else {
              completes++;
              data = {};
            }
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'success': true, 'data': data},
              ),
            );
          },
        ),
      );
      final adapter = PayloadAdapter();
      cloud.payload.httpClientAdapter = adapter;
      final session = <String, dynamic>{};
      await expectLater(
        cloud.upload(
          file,
          'parent',
          'cipher',
          hash,
          session,
          token: UploadCancellationToken(),
          checkpoint: () async {
            if ((session['parts'] as List? ?? []).isNotEmpty &&
                session['complete'] != true)
              throw StateError('simulated process loss');
          },
          progress: (_, _) {},
        ),
        throwsStateError,
      );
      expect(session['parts'], [1]);
      expect(adapter.sent, [
        [1, 2, 3, 4, 5],
      ]);
      await cloud.upload(
        file,
        'parent',
        'cipher',
        hash,
        session,
        token: UploadCancellationToken(),
        checkpoint: () async {},
        progress: (_, _) {},
      );
      expect(creates, 1);
      expect(completes, 1);
      expect(adapter.sent.length, 1);
      expect(session['complete'], true);
    },
  );
  test('provider rapid result avoids every payload PUT', () async {
    final temp = await Directory.systemTemp.createTemp('cloud139-rapid-');
    addTearDown(() => temp.delete(recursive: true));
    final file = await File('${temp.path}/cipher').writeAsBytes([1]);
    final cloud = Cloud139(
      base64Encode(utf8.encode('basic:13900000000:token')),
      apiHost: 'https://personal.yun.139.com/hcy',
    );
    addTearDown(cloud.close);
    cloud.control.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: {
              'success': true,
              'data': {
                'fileId': 'existing',
                'fileName': 'cipher',
                'exist': true,
              },
            },
          ),
        ),
      ),
    );
    final adapter = PayloadAdapter();
    cloud.payload.httpClientAdapter = adapter;
    final session = await cloud.upload(
      file,
      'parent',
      'cipher',
      sha256.convert([1]).toString(),
      {},
      token: UploadCancellationToken(),
      checkpoint: () async {},
      progress: (_, _) {},
    );
    expect(session['complete'], true);
    expect(session['rapid'], true);
    expect(adapter.sent, isEmpty);
  });
}
