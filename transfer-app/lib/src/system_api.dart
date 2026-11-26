import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

String taskId() => List.generate(
  24,
  (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

bool isLocalServerHost(String host) {
  if (host == 'localhost' || host.endsWith('.local')) return true;
  final address = InternetAddress.tryParse(host);
  if (address == null) return false;
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return bytes[0] == 127 ||
        bytes[0] == 10 ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31);
  }
  return address.isLoopback ||
      (bytes[0] & 0xfe) == 0xfc ||
      (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80);
}

dynamic decodeApiResponse(dynamic value) {
  if (value is! String) return value;
  try {
    return jsonDecode(value);
  } on FormatException {
    throw StateError('服务地址返回异常，请检查是否为 ImageFind 地址');
  }
}

Map<String, dynamic> decodeApiMap(dynamic value) {
  final decoded = decodeApiResponse(value);
  if (decoded is! Map || decoded.keys.any((key) => key is! String)) {
    throw StateError('服务响应异常，请重试');
  }
  return Map<String, dynamic>.from(decoded);
}

Map<String, dynamic> decodeLoginSession(dynamic value) {
  final session = decodeApiMap(value);
  if (session['detail'] is String) throw StateError(session['detail']);
  for (final field in ['session_token', 'csrf_token', 'refresh_token']) {
    if (session[field] is! String || (session[field] as String).isEmpty) {
      throw StateError('登录未成功，请检查服务地址后重试');
    }
  }
  return session;
}

Future<T> credentialLock<T>(Future<T> Function() action) async {
  const lock = MethodChannel('imagefind/auth_lock');
  await lock.invokeMethod<void>('acquire');
  try {
    return await action();
  } finally {
    await lock.invokeMethod<void>('release');
  }
}

Future<Map<String, dynamic>> storedMap(String key) async {
  final raw = await TransferApi.storage.read(key: key);
  if (raw == null) return {};
  try {
    return decodeApiMap(raw);
  } on Object {
    return {};
  }
}

class TransferApi {
  static const storage = FlutterSecureStorage();
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 45),
    ),
  );
  String root = '';
  Map<String, dynamic> session = {};
  Future<bool> restore() async {
    final raw = await storage.read(key: 'transfer_system');
    if (raw == null) return false;
    try {
      final value = decodeApiMap(raw);
      final address = value['root'];
      if (address is! String || address.isEmpty) throw const FormatException();
      final restored = decodeLoginSession(value['session']);
      root = address;
      session = restored;
      return true;
    } on Object {
      root = '';
      session = {};
      return false;
    }
  }

  Future<void> persist() => storage.write(
    key: 'transfer_system',
    value: jsonEncode({'root': root, 'session': session}),
  );
  Future<void> login(
    String address,
    String password, {
    Future<void> Function()? beforeServerChange,
  }) async {
    final uri = Uri.parse(address.trim().replaceFirst(RegExp(r'/+$'), ''));
    final privateHost = isLocalServerHost(uri.host);
    if (!{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.scheme == 'http' && !privateHost))
      throw StateError('请输入 HTTPS 服务地址，局域网可使用 HTTP');
    var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    if (path.endsWith('/api/v1')) path = path.substring(0, path.length - 7);
    if (path.endsWith('/api')) path = path.substring(0, path.length - 4);
    final nextRoot = Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path,
    ).toString();
    final response = await dio.post(
      '$nextRoot/api/v1/auth/device/login',
      data: {'password': password, 'remember_device': true},
    );
    final nextSession = decodeLoginSession(response.data);
    if (root.isNotEmpty && root != nextRoot) await beforeServerChange?.call();
    await credentialLock(() async {
      root = nextRoot;
      session = nextSession;
      await persist();
      await storage.write(
        key: 'transfer_login',
        value: jsonEncode({'root': root, 'password': password}),
      );
    });
  }

  Map<String, String> get headers => {
    'Cookie': 'imagefind_session=${session['session_token']}',
    'X-CSRF-Token': '${session['csrf_token']}',
  };
  Future<void> _refresh() => credentialLock(() async {
    final previous = session['session_token'];
    await restore();
    if (session['session_token'] != previous) return;
    if (session['refresh_token'] == null) throw StateError('系统登录已失效');
    // Persist before sending: a lost response must reuse the rotation request id.
    session['refresh_request_id'] ??= taskId();
    await persist();
    final response = await dio.post(
      '$root/api/v1/auth/device/refresh',
      data: {
        'refresh_token': session['refresh_token'],
        'request_id': session['refresh_request_id'],
      },
    );
    session = decodeLoginSession(response.data);
    await persist();
  });

  Future<dynamic> request(
    String path, {
    String method = 'GET',
    dynamic data,
    Map<String, dynamic>? query,
    bool retry = true,
  }) async {
    await restore();
    if (root.isEmpty) throw StateError('请先登录系统');
    try {
      return decodeApiResponse(
        (await dio.request(
          '$root/api/v1/$path',
          data: data,
          queryParameters: query,
          options: Options(
            method: method,
            headers: headers,
            receiveTimeout: path.endsWith('/verify-content')
                ? const Duration(minutes: 30)
                : null,
          ),
        )).data,
      );
    } on DioException catch (e) {
      if (retry && e.response?.statusCode == 401) {
        await _refresh();
        return request(
          path,
          method: method,
          data: data,
          query: query,
          retry: false,
        );
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> map(
    String path, {
    String method = 'GET',
    dynamic data,
  }) async => decodeApiMap(await request(path, method: method, data: data));
  Future<Map<String, dynamic>> crypto(String source) =>
      map('direct-transfers/libraries/$source/crypto');
  Future<String> encode(String source, String path) async =>
      (await map(
            'direct-transfers/paths',
            method: 'POST',
            data: {'source_id': source, 'path': path},
          ))['physical_key']
          as String;
  Future<void> logout() async {
    try {
      await request(
        'auth/device/revoke',
        method: 'POST',
        data: {'refresh_token': session['refresh_token']},
      );
    } catch (_) {
      /* Local credentials must still be removed. */
    }
    await credentialLock(() async {
      await storage.delete(key: 'transfer_system');
      await storage.delete(key: 'transfer_login');
      session = {};
      root = '';
    });
  }
}

String errorMessage(Object error) {
  if (error is DioException) {
    dynamic body = error.response?.data;
    try {
      body = decodeApiResponse(body);
    } on StateError {
      /* Use the network message. */
    }
    if (body is Map && body['detail'] is String)
      return body['detail'] as String;
    if (error.response?.statusCode == 401) return '登录已失效，请重新登录';
    return '网络请求失败，请检查连接后重试';
  }
  if (error is FileSystemException)
    return error.message.isEmpty ? '无法读写文件，请检查空间、目录权限和连接状态' : error.message;
  return error.toString().replaceFirst('Bad state: ', '');
}
