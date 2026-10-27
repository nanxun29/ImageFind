import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/cloud139.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class VisibleCloud extends Cloud139 {
  VisibleCloud(this.objects) : super('');
  final List<Map<String, dynamic>?> objects;
  int reads = 0;
  @override
  Future<Map<String, dynamic>?> child(String parent, String name) async {
    return objects[reads++ < objects.length ? reads - 1 : objects.length - 1];
  }
}

void main() {
  test('move waits for exact object and complete length', () async {
    final cloud = VisibleCloud([
      null,
      {'fileId': 'file', 'size': 0},
      {'fileId': 'file', 'size': 12},
    ]);
    addTearDown(cloud.close);
    await cloud.confirmMove(
      'parent',
      'movie.mp4',
      'file',
      12,
      wait: (_) async {},
    );
    expect(cloud.reads, 3);
  });
  test('move timeout keeps the staging object and permits retry', () async {
    final cloud = VisibleCloud([null]);
    addTearDown(cloud.close);
    await expectLater(
      cloud.confirmMove(
        'parent',
        'movie.mp4',
        'file',
        12,
        attempts: 2,
        wait: (_) async {},
      ),
      throwsStateError,
    );
    expect(cloud.reads, 2);
  });
  test(
    'move never accepts a replacement with the same name or wrong length',
    () async {
      final cloud = VisibleCloud([
        {'fileId': 'other', 'size': 12},
      ]);
      addTearDown(cloud.close);
      await expectLater(
        cloud.confirmMove(
          'parent',
          'movie.mp4',
          'file',
          12,
          wait: (_) async {},
        ),
        throwsStateError,
      );
      final short = VisibleCloud([
        {'fileId': 'file', 'size': 11},
      ]);
      addTearDown(short.close);
      await expectLater(
        short.confirmMove(
          'parent',
          'movie.mp4',
          'file',
          12,
          attempts: 1,
          wait: (_) async {},
        ),
        throwsStateError,
      );
    },
  );
  test('cancelled move does not observe or remove staging', () async {
    final cloud = VisibleCloud([null]);
    addTearDown(cloud.close);
    final token = UploadCancellationToken()..cancel();
    await expectLater(
      cloud.confirmMove('parent', 'movie.mp4', 'file', 12, token: token),
      throwsA(isA<UploadPaused>()),
    );
    expect(cloud.reads, 0);
  });
  test(
    'restored completed upload goes directly to promotion with no payload requests',
    () async {
      final temp = await Directory.systemTemp.createTemp('move-resume');
      addTearDown(() => temp.delete(recursive: true));
      final file = await File('${temp.path}/payload').writeAsBytes([1, 2, 3]);
      final cloud = Cloud139(base64Encode(utf8.encode('basic:account:token')));
      addTearDown(cloud.close);
      var requests = 0;
      cloud.control.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
      cloud.payload.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
      final session = Map<String, dynamic>.from(
        jsonDecode('{"fileId":"file","complete":true,"parts":[1]}'),
      );
      await cloud.upload(
        file,
        'staging',
        'movie.mp4',
        List.filled(64, 'a').join(),
        session,
        token: UploadCancellationToken(),
        checkpoint: () async {},
        progress: (_, _) {},
      );
      expect(requests, 0);
      expect(session['fileId'], 'file');
    },
  );
}
