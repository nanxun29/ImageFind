import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/cloud139.dart';
import 'package:imagefind_transfer/src/directory_binding.dart';
import 'package:imagefind_transfer/src/system_api.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

class BindingApi extends TransferApi {
  int challenges = 0, verifies = 0;
  Object? failure;
  @override
  Future<Map<String, dynamic>> map(
    String path, {
    String method = 'GET',
    dynamic data,
  }) async {
    if (path == 'direct-transfers/bindings') {
      challenges++;
      return {
        'binding_id': 'test-binding',
        'probe_name': '.imagefind-bind-test-binding',
        'probe_content': 'a' * 64,
      };
    }
    verifies++;
    if (failure != null) throw failure!;
    return {'verified': true};
  }
}

class BindingCloud extends Cloud139 {
  BindingCloud() : super('');
  bool visible = false;
  int uploads = 0, deletes = 0;
  @override
  String get account => 'test-account';
  @override
  Future<Map<String, dynamic>> upload(
    File file,
    String parent,
    String name,
    String sha,
    Map<String, dynamic> session, {
    required UploadCancellationToken token,
    required Future<void> Function() checkpoint,
    required void Function(int, int) progress,
    void Function(int)? onPayloadBytes,
  }) async {
    uploads++;
    expect(await file.readAsString(), 'a' * 64);
    session.addAll({'fileId': 'proof-file', 'complete': true});
    await checkpoint();
    return session;
  }

  @override
  Future<Map<String, dynamic>?> child(String parent, String name) async =>
      visible ? {'fileId': 'proof-file', 'name': name, 'size': 64} : null;
  @override
  Future<void> trash(String id) async {
    deletes++;
  }
}

DioException responseError(int code, Map<String, dynamic> body) => DioException(
  requestOptions: RequestOptions(path: '/verify'),
  response: Response(
    requestOptions: RequestOptions(path: '/verify'),
    statusCode: code,
    data: body,
  ),
  type: DioExceptionType.badResponse,
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
    'pending proof resumes after restart without another upload or challenge',
    () async {
      final temp = await Directory.systemTemp.createTemp('binding-test');
      addTearDown(() => temp.delete(recursive: true));
      final api = BindingApi()..root = 'https://nas.test';
      final cloud = BindingCloud();
      addTearDown(cloud.close);
      Future<Map<String, dynamic>> bind() =>
          DirectoryBinding(api, cloud, temp).bind(
            source: 'source',
            root: 'folder-id',
            rootName: '媒体库',
            libraryName: '测试',
            status: (_) {},
            timeout: Duration.zero,
            interval: Duration.zero,
          );
      await expectLater(bind(), throwsStateError);
      expect(
        (await storedMap('transfer_pending_binding'))['binding_id'],
        'test-binding',
      );
      expect(await temp.list().length, 0);
      cloud.visible = true;
      expect((await bind())['binding_id'], 'test-binding');
      expect(api.challenges, 1);
      expect(cloud.uploads, 1);
      expect(cloud.deletes, 1);
      expect(await storedMap('transfer_pending_binding'), isEmpty);
      expect(
        (await storedMap('transfer_binding'))['cloud_root_id'],
        'folder-id',
      );
    },
  );
  test(
    'terminal verification errors stop immediately and discard the pending proof',
    () async {
      final temp = await Directory.systemTemp.createTemp('binding-test');
      addTearDown(() => temp.delete(recursive: true));
      final api = BindingApi()
        ..root = 'https://nas.test'
        ..failure = responseError(409, {
          'code': 'proof_content_mismatch',
          'retryable': false,
        });
      final cloud = BindingCloud()..visible = true;
      addTearDown(cloud.close);
      await expectLater(
        DirectoryBinding(api, cloud, temp).bind(
          source: 'source',
          root: 'folder',
          rootName: '媒体',
          libraryName: '测试',
          status: (_) {},
        ),
        throwsA(isA<DioException>()),
      );
      expect(api.verifies, 1);
      expect(await storedMap('transfer_pending_binding'), isEmpty);
      expect(cloud.deletes, 1);
    },
  );
  test('retry only pending proofs and transient remote failures', () {
    expect(retryBinding(responseError(409, {'retryable': true})), true);
    expect(retryBinding(responseError(503, {})), true);
    expect(
      retryBinding(responseError(409, {'detail': '尚未发现验证文件，请确认目录'})),
      true,
    );
    for (final code in [400, 401, 403, 404]) {
      expect(retryBinding(responseError(code, {})), false);
    }
    expect(retryBinding(responseError(409, {'retryable': false})), false);
  });
}
