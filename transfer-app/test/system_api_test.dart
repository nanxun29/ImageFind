import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/system_api.dart';

class LoginAdapter implements HttpClientAdapter {
  LoginAdapter(this.body);
  String body;
  String? requested;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requested = options.uri.toString();
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class RefreshAdapter implements HttpClientAdapter {
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.endsWith('/auth/device/refresh')) {
      requests.add('${options.data['request_id']}');
      if (requests.length == 1)
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        );
      return ResponseBody.fromString(
        jsonEncode({
          'session_token': 'next',
          'csrf_token': 'csrf-next',
          'refresh_token': 'refresh-next',
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    return ResponseBody.fromString(
      '{}',
      '${options.headers['Cookie']}'.contains('=next') ? 200 : 401,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('imagefind/auth_lock'),
        (_) async => null,
      );

  test(
    'plain text JSON login persists a valid session and rejects HTML without replacing it',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final session = {
        'session_token': 'session',
        'csrf_token': 'csrf',
        'refresh_token': 'refresh',
      };
      final adapter = LoginAdapter(jsonEncode(session));
      final api = TransferApi()..dio.httpClientAdapter = adapter;
      await api.login('http://192.168.1.5:8080/api/v1/', 'password');
      expect(
        adapter.requested,
        'http://192.168.1.5:8080/api/v1/auth/device/login',
      );
      expect(api.session, session);
      final saved = await storedMap('transfer_login');
      expect(saved['root'], api.root);
      expect(saved['password'], 'password');
      adapter.body = '<html>not ImageFind</html>';
      await expectLater(
        api.login('http://192.168.1.6', 'password'),
        throwsStateError,
      );
      expect(api.root, 'http://192.168.1.5:8080');
      expect(await api.restore(), true);
      expect(api.session, session);
      FlutterSecureStorage.setMockInitialValues({'transfer_system': '{broken'});
      expect(await api.restore(), false);
      expect(api.session, isEmpty);
    },
  );
  test('login accepts objects and JSON text and rejects invalid responses', () {
    final session = {
      'session_token': 'session',
      'csrf_token': 'csrf',
      'refresh_token': 'refresh',
    };
    expect(decodeLoginSession(session), session);
    expect(decodeLoginSession(jsonEncode(session)), session);
    for (final value in [
      '<html>Login</html>',
      '{broken',
      '[]',
      'null',
      {},
      {'session_token': 1},
      {'detail': '密码不正确'},
    ]) {
      expect(() => decodeLoginSession(value), throwsStateError);
    }
    expect(decodeApiResponse('[1,2]'), [1, 2]);
    expect(() => decodeApiMap('[1,2]'), throwsStateError);
  });
  test(
    'lost refresh response retains credentials and reuses the rotation request id',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final api = TransferApi()
        ..root = 'https://nas.test'
        ..session = {
          'session_token': 'old',
          'csrf_token': 'csrf',
          'refresh_token': 'refresh',
        };
      final adapter = RefreshAdapter();
      api.dio.httpClientAdapter = adapter;
      await api.persist();
      await expectLater(api.map('probe'), throwsA(isA<DioException>()));
      final saved = await storedMap('transfer_system');
      expect(saved['session']['refresh_token'], 'refresh');
      expect(saved['session']['refresh_request_id'], isNotEmpty);
      await api.map('probe');
      expect(adapter.requests.length, 2);
      expect(adapter.requests[0], adapter.requests[1]);
      expect(api.session['session_token'], 'next');
      expect(
        (await storedMap('transfer_system'))['session']['refresh_token'],
        'refresh-next',
      );
    },
  );
  test(
    'HTTP allowance checks literal LAN addresses rather than public domain prefixes',
    () {
      for (final host in [
        'localhost',
        'nas.local',
        '10.1.2.3',
        '192.168.5.1',
        '172.16.0.1',
        '172.31.255.254',
        '127.0.0.1',
        '::1',
        'fd00::1',
        'fe80::1',
      ]) {
        expect(isLocalServerHost(host), true, reason: host);
      }
      for (final host in [
        '10.attacker.example',
        '192.168.attacker.example',
        '172.32.1.1',
        '8.8.8.8',
        '2001:4860:4860::8888',
        'example.com',
      ]) {
        expect(isLocalServerHost(host), false, reason: host);
      }
    },
  );
}
