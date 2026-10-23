import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_memory.dart';
import 'direct_media.dart';
import 'download_validation.dart';
import 'models.dart';
import 'upload_api.dart';

class CatalogPage<T> {
  const CatalogPage(this.items, this.nextCursor);
  final List<T> items;
  final String? nextCursor;
}

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

/// The server, or something in front of it, answered with a non-JSON body.
///
/// A flaky path (router error page, captive portal, fnOS gateway HTML) can
/// return an HTML document with HTTP 200.  That used to escape as a raw
/// `FormatException` from `jsonDecode` and read as an unexplainable failure, so
/// it is surfaced explicitly and treated as retryable by the upload engine.
class ApiResponseFormatException extends ApiException {
  const ApiResponseFormatException(super.message, {super.statusCode});
}

Future<Map<String, dynamic>> requestDirectAccessWithCompatibility({
  required Future<Map<String, dynamic>> Function() getRequest,
  required Future<Map<String, dynamic>> Function() postRequest,
}) async {
  try {
    return await getRequest();
  } on ApiException catch (error) {
    if (error.statusCode != HttpStatus.methodNotAllowed) rethrow;
    try {
      return await postRequest();
    } on ApiException catch (fallbackError) {
      if (fallbackError.statusCode == HttpStatus.methodNotAllowed) {
        throw const ApiException(
          '服务器或网关版本不支持直连控制接口，请更新 ImageFind 后重试。',
          statusCode: HttpStatus.methodNotAllowed,
        );
      }
      rethrow;
    }
  }
}

class UploadChunkSlice {
  const UploadChunkSlice(this.index, this.offset, this.length);
  final int index;
  final int offset;
  final int length;
}

List<UploadChunkSlice> pendingUploadChunks({
  required int sizeBytes,
  required int chunkSize,
  Set<int> received = const {},
}) {
  if (sizeBytes <= 0 || chunkSize <= 0) return const [];
  final total = (sizeBytes / chunkSize).ceil();
  return [
    for (var index = 0; index < total; index++)
      if (!received.contains(index))
        UploadChunkSlice(
          index,
          index * chunkSize,
          (sizeBytes - index * chunkSize).clamp(0, chunkSize),
        ),
  ];
}

Stream<Map<String, dynamic>> decodeServerEvents(
  Stream<List<int>> bytes,
) async* {
  final lines = bytes.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (!line.startsWith('data:')) continue;
    final raw = line.substring(5).trim();
    if (raw.isEmpty) continue;
    final decoded = jsonDecode(raw);
    if (decoded is Map) yield Map<String, dynamic>.from(decoded);
  }
}

class ImageFindApi implements UploadApi {
  ImageFindApi(
    this._storage, {
    this.requestTimeout = const Duration(seconds: 30),
  }) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final sameServer =
              _apiRoot != null &&
              options.uri.toString().startsWith('$_apiRoot/');
          if (sameServer && _cookie?.isNotEmpty == true)
            options.headers[HttpHeaders.cookieHeader] = _cookie;
          if (!{
                'GET',
                'HEAD',
                'OPTIONS',
              }.contains(options.method.toUpperCase()) &&
              sameServer &&
              _csrf?.isNotEmpty == true) {
            options.headers['X-CSRF-Token'] = _csrf;
          }
          handler.next(options);
        },
        onError: (error, handler) async {
          if (error.response?.statusCode == 401 &&
              _apiRoot != null &&
              error.requestOptions.uri.toString().startsWith('$_apiRoot/') &&
              !error.requestOptions.path.contains('/auth/') &&
              error.requestOptions.extra['sessionRetried'] != true &&
              _refreshToken != null) {
            try {
              if (await renewSession()) {
                error.requestOptions.extra['sessionRetried'] = true;
                handler.resolve(
                  await _dio.fetch<dynamic>(error.requestOptions),
                );
                return;
              }
            } catch (renewalError) {
              handler.reject(
                DioException(
                  requestOptions: error.requestOptions,
                  error: renewalError,
                  type: DioExceptionType.connectionError,
                ),
              );
              return;
            }
          }
          handler.next(error);
        },
      ),
    );
  }

  static const _serverKey = 'imagefind.server';
  static const _cookieKey = 'imagefind.session.cookie';
  static const _csrfKey = 'imagefind.session.csrf';
  static const _sessionKey = 'imagefind.session.v2';
  static const _oauthChannel = MethodChannel('imagefind/oauth');
  static const _authLock = MethodChannel('imagefind/auth_lock');
  String? _refreshToken, _deviceId;
  Future<bool>? _renewing;
  int _oauthGeneration = 0;
  final FlutterSecureStorage _storage;

  /// Hard ceiling for one JSON request; see [_bounded].
  final Duration requestTimeout;
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      responseType: ResponseType.json,
      headers: {HttpHeaders.acceptHeader: 'application/json'},
    ),
  );
  String? _apiRoot;
  String? _serverRoot;
  String? _cookie;
  String? _csrf;
  bool _remember = true;
  int _sessionGeneration = 0;
  final catalogMemory = CatalogMemory();
  Future<void> _sessionStorageWork = Future.value();

  Future<void> _writeSessionStorage(Future<void> Function() work) {
    final operation = _sessionStorageWork.then((_) => work());
    _sessionStorageWork = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _deleteStoredSession() => _writeSessionStorage(() async {
    await _storage.delete(key: _sessionKey);
    await _storage.delete(key: _cookieKey);
    await _storage.delete(key: _csrfKey);
  });

  String? get serverRoot => _serverRoot;
  bool get isConfigured => _apiRoot != null;
  // Direct mode currently has one administrator account per server. Cookies
  // rotate on login, and must never be used as the durable account identity.
  Map<String, dynamic> get transferSession => {
    'server': _serverRoot,
    'cookie': _cookie,
    'csrf': _csrf,
    'account': 'admin',
    'remember': _remember,
    'refresh_token': _refreshToken,
    'device_id': _deviceId,
  };

  void useTransferSession(Map<String, dynamic> session) {
    _sessionGeneration++;
    catalogMemory.clear();
    _configure('${session['server']}');
    _cookie = session['cookie'] as String?;
    _csrf = session['csrf'] as String?;
    _remember = session['remember'] != false;
    _refreshToken = session['refresh_token'] as String?;
    _deviceId = session['device_id'] as String?;
  }

  Map<String, String> get mediaHeaders => _cookie?.isNotEmpty == true
      ? {HttpHeaders.cookieHeader: _cookie!}
      : const {};

  Future<bool> restore() async {
    final generation = ++_sessionGeneration;
    catalogMemory.clear();
    await _sessionStorageWork;
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    final saved = preferences.getString(_serverKey);
    final legacyServer = saved == null
        ? await _storage.read(key: _serverKey)
        : null;
    final server = saved ?? legacyServer;
    if (generation != _sessionGeneration) return false;
    if (server == null || server.isEmpty) return false;
    _configure(server);
    _cookie = null;
    _csrf = null;
    _refreshToken = null;
    _deviceId = null;
    await preferences.setString(_serverKey, _serverRoot!);
    final encoded = await _storage.read(key: _sessionKey);
    if (generation != _sessionGeneration) return false;
    if (encoded != null) {
      final session = jsonDecode(encoded) as Map<String, dynamic>;
      if (session['server'] != _serverRoot) return false;
      _cookie = session['cookie'] as String?;
      _csrf = session['csrf'] as String?;
      _refreshToken = session['refresh_token'] as String?;
      _deviceId = session['device_id'] as String?;
    } else {
      final oldServer = legacyServer ?? await _storage.read(key: _serverKey);
      if (oldServer == null) return false;
      final old = ImageFindApi(_storage).._configure(oldServer);
      if (old.serverRoot != _serverRoot) return false;
      final cookie = await _storage.read(key: _cookieKey);
      final csrf = await _storage.read(key: _csrfKey);
      if (generation != _sessionGeneration) return false;
      _cookie = cookie;
      _csrf = csrf;
      if (_cookie?.isNotEmpty == true) await _persistSession();
    }
    _remember = true;
    return _cookie?.isNotEmpty == true;
  }

  Future<void> _persistSession() async {
    if (!_remember) return;
    final value = jsonEncode({
      'server': _serverRoot,
      'cookie': _cookie,
      'csrf': _csrf,
      'refresh_token': _refreshToken,
      'device_id': _deviceId,
    });
    await _writeSessionStorage(
      () => _storage.write(key: _sessionKey, value: value),
    );
  }

  Future<ServerStatus> connect(String rawUrl) async {
    final generation = ++_sessionGeneration;
    catalogMemory.clear();
    final uri = _validateServer(rawUrl);
    // Probe a new address without sending the previous server's credentials.
    final probe = ImageFindApi(_storage, requestTimeout: requestTimeout)
      .._configure(uri.toString());
    try {
      final response = await probe._bounded(
        (token) => probe._dio.get<Map<String, dynamic>>(
          '${probe._apiRoot}/status',
          cancelToken: token,
        ),
      );
      final status = ServerStatus.fromJson(response.data ?? const {});
      if (status.accessMode != 'direct') {
        throw const ApiException(
          '这是 fnOS 网关专属地址。请在 ImageFind 设置中开启直接 Web/API 访问后，填写直连地址。',
        );
      }
      if (generation != _sessionGeneration)
        throw const ApiException('连接已被新的操作替代。');
      if (_serverRoot != probe.serverRoot) {
        _cookie = null;
        _csrf = null;
        _refreshToken = null;
        _deviceId = null;
        await _deleteStoredSession();
      }
      if (generation != _sessionGeneration)
        throw const ApiException('连接已被新的操作替代。');
      _configure(probe.serverRoot!);
      final preferences = await SharedPreferences.getInstance();
      if (generation != _sessionGeneration)
        throw const ApiException('连接已被新的操作替代。');
      await preferences.setString(_serverKey, _serverRoot!);
      return status;
    } on DioException catch (error) {
      throw _mapError(error, connection: true);
    } finally {
      probe._dio.close(force: true);
    }
  }

  Future<void> login(
    String password, {
    bool setup = false,
    bool remember = true,
  }) async {
    _requireConfigured();
    final generation = ++_sessionGeneration;
    catalogMemory.clear();
    try {
      Response<Map<String, dynamic>> response;
      try {
        response = await _dio.post<Map<String, dynamic>>(
          '$_apiRoot/${setup ? 'setup' : 'auth/device/login'}',
          data: {'password': password, 'remember_device': remember},
        );
      } on DioException catch (error) {
        if (setup || ![404, 405].contains(error.response?.statusCode)) rethrow;
        response = await _dio.post<Map<String, dynamic>>(
          '$_apiRoot/auth/login',
          data: {'password': password, 'remember_device': remember},
        );
      }
      if (generation != _sessionGeneration)
        throw const ApiException('登录已被新的操作替代。');
      final data = response.data ?? const {};
      _refreshToken = data['refresh_token'] as String?;
      _deviceId = data['device_id'] as String?;
      _csrf = data['csrf_token']?.toString();
      _cookie = _extractCookie(response.headers.map['set-cookie']);
      if (_cookie == null || _csrf == null)
        throw const ApiException('服务器未返回有效会话，请检查反向代理 Cookie 配置。');
      _remember = remember;
      if (remember) {
        await _persistSession();
      } else {
        await _deleteStoredSession();
      }
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<bool> verifySession() async {
    if (_apiRoot == null || _cookie == null) return false;
    final generation = _sessionGeneration;
    try {
      final response = await _bounded(
        (token) => _dio.get<Map<String, dynamic>>(
          '$_apiRoot/auth/me',
          cancelToken: token,
        ),
      );
      if (generation != _sessionGeneration)
        throw const ApiException('会话已变更，请重试。');
      final csrf = response.data?['csrf']?.toString();
      if (csrf?.isNotEmpty == true) {
        _csrf = csrf;
        await _persistSession();
      }
      final authenticated = response.data?['authenticated'];
      if (authenticated is! bool)
        throw const ApiException('服务器未返回有效的会话状态，请重试连接。');
      return authenticated;
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) return await renewSession();
      throw _mapError(error);
    }
  }

  String _randomToken() => base64UrlEncode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  ).replaceAll('=', '');

  String get _passwordKey =>
      'imagefind.password.${base64UrlEncode(utf8.encode(_serverRoot ?? ""))}';
  Future<String?> savedPassword() => _storage.read(key: _passwordKey);
  Future<void> rememberPassword(String? password) async {
    if (password == null) {
      await _storage.delete(key: _passwordKey);
    } else {
      await _storage.write(key: _passwordKey, value: password);
    }
  }

  Future<bool> renewSession() async {
    if (_refreshToken == null) return false;
    if (_renewing != null) return _renewing!;
    final operation = _renewSession();
    _renewing = operation;
    try {
      return await operation;
    } finally {
      _renewing = null;
    }
  }

  Future<bool> _renewSession() async {
    final generation = _sessionGeneration;
    if (Platform.isAndroid) await _authLock.invokeMethod<void>('acquire');
    try {
      final saved = await _storage.read(key: _sessionKey);
      if (saved != null) {
        final session = jsonDecode(saved) as Map<String, dynamic>;
        if (session['server'] == _serverRoot &&
            session['refresh_token'] != null &&
            session['refresh_token'] != _refreshToken) {
          if (generation != _sessionGeneration) return false;
          _cookie = session['cookie'] as String?;
          _csrf = session['csrf'] as String?;
          _refreshToken = session['refresh_token'] as String?;
          _deviceId = session['device_id'] as String?;
          return true;
        }
      }
      final token = _refreshToken;
      if (token == null) return false;
      final pendingKey =
          'imagefind.refresh.${sha256.convert(utf8.encode(token))}';
      var requestId = await _storage.read(key: pendingKey);
      requestId ??= _randomToken();
      await _storage.write(key: pendingKey, value: requestId);
      try {
        final response = await _dio.post<Map<String, dynamic>>(
          '$_apiRoot/auth/device/refresh',
          data: {'refresh_token': token, 'request_id': requestId},
        );
        if (generation != _sessionGeneration) return false;
        await _acceptDeviceSession(response.data!);
        await _storage.delete(key: pendingKey);
        return true;
      } on DioException catch (error) {
        if (error.response?.statusCode == 401) return false;
        throw _mapError(error);
      }
    } finally {
      if (Platform.isAndroid) await _authLock.invokeMethod<void>('release');
    }
  }

  Future<void> _acceptDeviceSession(Map<String, dynamic> data) async {
    final token = data['session_token'] as String?;
    if (token == null || data['csrf_token'] == null)
      throw const ApiException('服务器未返回有效登录信息');
    _cookie = 'imagefind_session=$token';
    _csrf = data['csrf_token'] as String;
    _refreshToken = data['refresh_token'] as String?;
    _deviceId = data['device_id'] as String?;
    _remember = true;
    await _persistSession();
  }

  Future<Map<String, dynamic>> loginMethods() async {
    try {
      return await getMap('auth/methods');
    } on ApiException catch (error) {
      if (error.statusCode == 404) return {};
      rethrow;
    }
  }

  Future<void> cancelOidc() async {
    _oauthGeneration++;
    _sessionGeneration++;
    catalogMemory.clear();
    await _storage.delete(key: 'imagefind.oauth.pending');
    if (Platform.isAndroid) await _oauthChannel.invokeMethod<void>('clear');
  }

  Future<bool> finishPendingOAuth() async {
    if (!Platform.isAndroid) return false;
    final generation = _sessionGeneration;
    final raw = await _oauthChannel.invokeMethod<String>('pending');
    if (raw == null) return false;
    final flow = await _storage.read(key: 'imagefind.oauth.pending');
    if (flow == null) return false;
    final value = jsonDecode(flow) as Map<String, dynamic>;
    if (value['server'] != _serverRoot)
      throw const ApiException('统一登录服务器已变化，请重试');
    final code = Uri.parse(raw).queryParameters['code'];
    if (code == null) throw const ApiException('统一登录未返回有效授权');
    Response<Map<String, dynamic>> response;
    try {
      response = await _dio.post<Map<String, dynamic>>(
        '$_apiRoot/auth/oidc/exchange',
        data: {'code': code, 'code_verifier': value['verifier']},
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) await cancelOidc();
      throw _mapError(error);
    }
    if (generation != _sessionGeneration)
      throw const ApiException('登录已被新的操作替代');
    await _acceptDeviceSession(response.data!);
    await _storage.delete(key: 'imagefind.oauth.pending');
    await _oauthChannel.invokeMethod<void>('clear');
    return true;
  }

  Future<void> loginOidc() async {
    final operation = ++_oauthGeneration;
    if (!Platform.isAndroid) throw const ApiException('当前平台暂不支持统一登录回调');
    final verifier = _randomToken();
    await _storage.write(
      key: 'imagefind.oauth.pending',
      value: jsonEncode({'server': _serverRoot, 'verifier': verifier}),
    );
    await _oauthChannel.invokeMethod<void>('clear');
    final response = await _dio.post<Map<String, dynamic>>(
      '$_apiRoot/auth/oidc/start',
      data: {
        'client': 'app',
        'code_challenge': base64UrlEncode(
          sha256.convert(utf8.encode(verifier)).bytes,
        ).replaceAll('=', ''),
      },
    );
    await _oauthChannel.invokeMethod<void>(
      'launch',
      response.data!['authorization_url'],
    );
    final until = DateTime.now().add(const Duration(minutes: 5));
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (operation != _oauthGeneration) throw const ApiException('统一登录已取消');
      if (await finishPendingOAuth()) return;
    }
    await cancelOidc();
    throw const ApiException('统一登录已取消或超时，请重试');
  }

  Future<void> logout() async {
    final generation = ++_sessionGeneration;
    catalogMemory.clear();
    try {
      if (_apiRoot != null && _refreshToken != null)
        await _dio.post<void>(
          '$_apiRoot/auth/device/revoke',
          data: {'refresh_token': _refreshToken},
        );
      if (_apiRoot != null && _cookie != null)
        await _dio.post<void>('$_apiRoot/auth/logout');
    } catch (_) {
      // Local session must still be cleared if the server is unavailable.
    }
    if (generation == _sessionGeneration) await clearSession();
  }

  Future<void> clearSession() async {
    _sessionGeneration++;
    catalogMemory.clear();
    _cookie = null;
    _csrf = null;
    _refreshToken = null;
    _deviceId = null;
    await _deleteStoredSession();
  }

  Future<CatalogPage<VideoRecord>> homePage(
    String channel, {
    String? cursor,
  }) async {
    final data = await getMap(
      'home/feed',
      query: {'channel': channel, 'limit': 24, 'cursor': ?cursor},
    );
    return CatalogPage(
      (data['items'] as List)
          .map(
            (value) => VideoRecord.fromJson(Map<String, dynamic>.from(value)),
          )
          .toList(),
      data['next_cursor'] as String?,
    );
  }

  Future<CatalogPage<VideoRecord>> videosPage({
    String? cursor,
    Map<String, dynamic> query = const {},
  }) async {
    final offset = cursor == null ? 0 : int.parse(cursor);
    final rows = await getList(
      'videos',
      query: {...query, 'limit': 24, 'offset': offset},
    );
    return CatalogPage(
      rows.map(VideoRecord.fromJson).toList(),
      rows.length == 24 ? '${offset + rows.length}' : null,
    );
  }

  Future<CatalogPage<PersonRecord>> peoplePage({String? cursor}) async {
    final data = await getMap(
      'people/page',
      query: {'limit': 30, 'cursor': ?cursor},
    );
    return CatalogPage(
      (data['items'] as List)
          .map(
            (value) => PersonRecord.fromJson(Map<String, dynamic>.from(value)),
          )
          .toList(),
      data['next_cursor'] as String?,
    );
  }

  Future<HomeFeed> home() async => HomeFeed.fromJson(await catalogMap('home'));
  Future<List<VideoRecord>> videos({
    Map<String, dynamic>? query,
    bool force = false,
  }) async => (await catalogList(
    'videos',
    query: query,
    force: force,
  )).map(VideoRecord.fromJson).toList();
  Future<VideoRecord> video(String videoId, {bool force = false}) async {
    final json = await catalogMap('videos/$videoId', force: force);
    final video = VideoRecord.fromJson(json);
    if (force) catalogMemory.updateVideo(videoId, json, video);
    return video;
  }

  Future<void> updateVideoMetadata(
    String videoId,
    Map<String, dynamic> changes,
  ) async {
    await patchMap('videos/$videoId/metadata', data: changes);
  }

  Future<void> assignVideoCollection(
    String videoId,
    String collectionId, {
    String? parentId,
  }) async {
    await postMap(
      'collections/$collectionId/videos',
      data: {
        'video_ids': [videoId],
        'parent_id': parentId,
        'append': true,
      },
    );
  }

  Future<Uint8List> previewVideoCover(String videoId, int timestampMs) async {
    _requireConfigured();
    try {
      final response = await _bounded(
        (token) => _dio.post<List<int>>(
          '$_apiRoot/videos/$videoId/cover/preview',
          data: FormData.fromMap({'timestamp_ms': timestampMs}),
          options: Options(responseType: ResponseType.bytes),
          cancelToken: token,
        ),
      );
      return Uint8List.fromList(response.data ?? const []);
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<Map<String, dynamic>> setVideoCover(
    String videoId, {
    int? timestampMs,
    String? imagePath,
    Uint8List? imageBytes,
    String? frameId,
  }) async {
    return postMap(
      'videos/$videoId/cover',
      data: FormData.fromMap({
        'timestamp_ms': ?timestampMs,
        'frame_id': ?frameId,
        if (imageBytes != null)
          'file': MultipartFile.fromBytes(imageBytes, filename: 'cover.webp'),
        if (imagePath != null)
          'file': await MultipartFile.fromFile(
            imagePath,
            filename: imagePath.split(Platform.pathSeparator).last,
          ),
      }),
    );
  }

  Future<List<CollectionRecord>> collections({bool force = false}) async =>
      (await catalogList(
        'collections',
        force: force,
      )).map(CollectionRecord.fromJson).toList();
  Future<List<PersonRecord>> people() async =>
      (await catalogList('people')).map(PersonRecord.fromJson).toList();

  CancelToken? _activeSearch;
  Object? _searchOwner;
  void cancelSearch({Object? owner}) {
    if (owner != null && !identical(owner, _searchOwner)) return;
    _activeSearch?.cancel('搜索已取消');
    _activeSearch = null;
  }

  Future<List<SearchHit>> search(
    String text, {
    String? imageId,
    Object? owner,
  }) async {
    cancelSearch();
    final token = CancelToken();
    _activeSearch = token;
    _searchOwner = owner;
    try {
      final response = await _dio
          .post<dynamic>(
            '$_apiRoot/search',
            data: {
              'text': text.trim().isEmpty ? null : text.trim(),
              'image_id': imageId,
              'limit': 60,
            },
            cancelToken: token,
            options: Options(receiveTimeout: const Duration(seconds: 150)),
          )
          .timeout(
            const Duration(seconds: 150),
            onTimeout: () {
              token.cancel();
              throw const ApiException('搜索超时，请主动重试');
            },
          );
      final data = _requireMap(response.data, 'search');
      return asJsonList(
        data['items'] ?? data['results'] ?? data['hits'] ?? const [],
      ).map(SearchHit.fromJson).toList();
    } on DioException catch (error) {
      throw _mapError(error);
    } finally {
      if (identical(_activeSearch, token)) _activeSearch = null;
    }
  }

  Future<String> uploadQueryImage(String path) async {
    _requireConfigured();
    final extension = path.split('.').last.toLowerCase();
    final mime = switch (extension) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'bmp' => 'image/bmp',
      _ => 'image/jpeg',
    };
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$_apiRoot/query-images',
        data: FormData.fromMap({
          'file': await MultipartFile.fromFile(
            path,
            filename: path.split(Platform.pathSeparator).last,
            contentType: DioMediaType.parse(mime),
          ),
        }),
        options: Options(sendTimeout: const Duration(minutes: 2)),
      );
      final id = response.data?['id']?.toString();
      if (id == null || id.isEmpty) {
        throw const ApiException('服务器未返回查询图片编号。');
      }
      return id;
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  /// Sources the server will actually accept an upload for.
  ///
  /// The server keeps writability inside `config` (see `StorageService`), so
  /// reading a top-level flag silently offered read-only local directories and
  /// only failed after the user had already picked a large file.
  Future<List<Map<String, dynamic>>> writableSources() async =>
      (await getList('sources')).where(_isWritableSource).toList();

  static bool _isWritableSource(Map<String, dynamic> item) {
    final config = asJsonMap(item['config']);
    if (config['writable'] == true) return true;
    if ('${config['driver']}' == 'alist') return true;
    return '${config['storage_backend']}' == 'openlist_native';
  }

  @override
  Future<UploadTaskRecord> createUpload({
    required String sourceId,
    required String relativePath,
    required String filename,
    required int sizeBytes,
    required String conflict,
    String? sha256,
    String? clientTaskId,
  }) async {
    final created = await postMap(
      'uploads',
      data: {
        'source_id': sourceId,
        'relative_path': relativePath,
        'filename': filename,
        'size_bytes': sizeBytes,
        'conflict': conflict,
        'sha256': ?sha256,
        'client_task_id': ?clientTaskId,
      },
    );
    final record = UploadTaskRecord.fromJson(created);
    if (record.id.isEmpty) throw const ApiException('服务器未能创建上传任务。');
    return record;
  }

  @override
  Future<UploadTaskRecord> uploadTask(String uploadId) async {
    try {
      return UploadTaskRecord.fromJson(await getMap('uploads/$uploadId'));
    } on ApiException catch (error) {
      if (error.statusCode == HttpStatus.notFound) {
        throw const UploadTaskGone('服务器上的上传任务已过期。');
      }
      rethrow;
    }
  }

  @override
  Future<UploadPage> uploadPage({int page = 1, int pageSize = 20}) async =>
      UploadPage.fromJson(
        await getMap(
          'uploads',
          query: {'page': '$page', 'page_size': '$pageSize'},
        ),
      );

  @override
  Future<void> sendUploadChunk({
    required String uploadId,
    required int index,
    required Uint8List bytes,
    required UploadCancellationToken cancelled,
    String? digest,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    _requireConfigured();
    if (cancelled.isCancelled) throw const UploadPaused();
    final cancelToken = CancelToken();
    cancelled.onCancel(() {
      if (!cancelToken.isCancelled) cancelToken.cancel();
    });
    final stopwatch = Stopwatch()..start();
    try {
      await _dio.put<Map<String, dynamic>>(
        '$_apiRoot/uploads/$uploadId/chunks/$index',
        // A fixed-length body lets dio set Content-Length itself, which is what
        // the server validates and what the web client sends.
        data: bytes,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        options: Options(
          contentType: 'application/octet-stream',
          headers: {'X-Chunk-SHA256': ?digest},
          // The server flushes and fsyncs each chunk before answering, and a
          // low-power NAS can take a while to do that for 16 MiB.
          sendTimeout: const Duration(minutes: 10),
          receiveTimeout: const Duration(minutes: 5),
        ),
      );
      debugPrint(
        '[if-upload] chunk $index ok ${bytes.length}B in ${stopwatch.elapsedMilliseconds}ms',
      );
    } on DioException catch (error) {
      debugPrint(
        '[if-upload] chunk $index failed after ${stopwatch.elapsedMilliseconds}ms: '
        '${error.type} ${error.message}',
      );
      if (error.type == DioExceptionType.cancel || cancelled.isCancelled) {
        throw const UploadPaused();
      }
      if (error.response?.statusCode == HttpStatus.notFound) {
        throw const UploadTaskGone('服务器上的上传任务已过期。');
      }
      throw _mapError(error);
    }
  }

  @override
  Future<Map<String, dynamic>> completeUpload(String uploadId) =>
      postMap('uploads/$uploadId/complete');

  @override
  Future<void> cancelUpload(String uploadId) => delete('uploads/$uploadId');

  @override
  Future<void> discardUploadRecovery(String uploadId) =>
      delete('uploads/$uploadId/recovery');

  @override
  Future<void> retryUpload(String uploadId) async {
    await postMap('uploads/$uploadId/retry');
  }

  Future<void> downloadVideoToFile({
    required VideoRecord video,
    required String partialPath,
    required int offset,
    bool proxy = false,
    DirectAccessManifest? directAccess,
    void Function(int received, int? total)? onProgress,
    UploadCancellationToken? cancelled,
  }) async {
    _requireConfigured();
    if (cancelled?.isCancelled == true) throw const UploadPaused();
    if (!proxy) {
      try {
        final manifest =
            directAccess ??
            await createDirectAccess(video.id, purpose: 'download');
        await downloadDirectMedia(
          manifest: manifest,
          refresh: () => createDirectAccess(video.id, purpose: 'download'),
          partialPath: partialPath,
          offset: offset,
          onProgress: onProgress,
          cancelled: cancelled,
        );
        return;
      } on DirectMediaException catch (error) {
        throw ApiException(error.message, statusCode: error.statusCode);
      } on FormatException catch (error) {
        throw ApiException('直连响应无效：${error.message}');
      }
    }
    final path = video.downloadUrl?.isNotEmpty == true
        ? video.downloadUrl!
        : '/api/v1/videos/${video.id}/download';
    var uri = absoluteUri(path);
    if (proxy) {
      uri = uri.replace(
        queryParameters: {...uri.queryParameters, 'mode': 'proxy'},
      );
    }
    try {
      final token = CancelToken();
      cancelled?.onCancel(() => token.cancel());
      final response = await _dio.get<ResponseBody>(
        uri.toString(),
        cancelToken: token,
        options: Options(
          responseType: ResponseType.stream,
          headers: offset > 0
              ? {HttpHeaders.rangeHeader: 'bytes=$offset-'}
              : null,
          receiveTimeout: const Duration(hours: 6),
        ),
      );
      final append =
          offset > 0 && response.statusCode == HttpStatus.partialContent;
      final start = append ? offset : 0;
      final contentRange = response.headers.value(
        HttpHeaders.contentRangeHeader,
      );
      final rangeTotal = contentRange?.split('/').last;
      final contentLength = int.tryParse(
        response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      final total =
          int.tryParse(rangeTotal ?? '') ??
          (contentLength == null ? null : start + contentLength);
      if (response.statusCode == HttpStatus.partialContent) {
        final range = RegExp(
          r'^bytes (\d+)-(\d+)/(\d+)$',
        ).firstMatch(contentRange ?? '');
        if (range == null ||
            int.parse(range.group(1)!) != offset ||
            int.parse(range.group(3)!) != total ||
            int.parse(range.group(2)!) + 1 != total) {
          token.cancel();
          throw const ApiException('服务器返回了错误的续传范围。');
        }
      }
      final rawEtag = response.headers.value(HttpHeaders.etagHeader);
      final etag = rawEtag?.startsWith('W/') == true ? null : rawEtag;
      final same = await checkpointDownloadSource(partialPath, {
        'video': video.id,
        'length': total,
        'etag': etag,
        'modified': response.headers.value(HttpHeaders.lastModifiedHeader),
      });
      if (append && !same) {
        token.cancel();
        await downloadVideoToFile(
          video: video,
          partialPath: partialPath,
          offset: 0,
          proxy: proxy,
          directAccess: directAccess,
          onProgress: onProgress,
          cancelled: cancelled,
        );
        return;
      }
      final sink = File(
        partialPath,
      ).openWrite(mode: append ? FileMode.append : FileMode.write);
      var received = start;
      try {
        await for (final chunk in response.data!.stream) {
          if (cancelled?.isCancelled == true) throw const UploadPaused();
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (total != null && received != total) {
        throw ApiException('下载中断：已接收 $received / $total 字节。');
      }
    } on DioException catch (error) {
      if (cancelled?.isCancelled == true) throw const UploadPaused();
      throw _mapError(error);
    }
  }

  Future<void> downloadBackupToFile(
    String exportId,
    String path, {
    required CancelToken cancelToken,
    void Function(int received, int total)? onProgress,
  }) async {
    _requireConfigured();
    try {
      final response = await _dio.download(
        '$_apiRoot/backups/${Uri.encodeComponent(exportId)}/download',
        path,
        cancelToken: cancelToken,
        onReceiveProgress: onProgress,
        options: Options(receiveTimeout: const Duration(hours: 6)),
      );
      final contentType =
          response.headers.value(HttpHeaders.contentTypeHeader) ?? '';
      if (!contentType.startsWith('application/vnd.imagefind.backup') &&
          !contentType.startsWith('application/octet-stream')) {
        throw const ApiException('服务器未返回备份文件，请重试');
      }
      final length = int.tryParse(
        response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      if (length != null && await File(path).length() != length) {
        throw const ApiException('备份下载不完整，请重试');
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
      throw _mapError(error);
    }
  }

  Stream<Map<String, dynamic>> events() async* {
    _requireConfigured();
    try {
      final response = await _dio.get<ResponseBody>(
        '$_apiRoot/events',
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: Duration.zero,
          headers: {HttpHeaders.acceptHeader: 'text/event-stream'},
        ),
      );
      yield* decodeServerEvents(response.data!.stream.cast<List<int>>());
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<List<MarkerRecord>> markers(String videoId) async => (await getList(
    'videos/$videoId/markers',
  )).map(MarkerRecord.fromJson).toList();
  Future<void> addMarker(String videoId, int positionMs, {String? title}) =>
      postMap(
        'videos/$videoId/markers',
        data: {'position_ms': positionMs, 'title': title},
      );
  Future<void> deleteMarker(String videoId, String markerId) =>
      delete('videos/$videoId/markers/$markerId');
  Future<void> updateVideoState(String videoId, Map<String, dynamic> data) =>
      patchMap('videos/$videoId/state', data: data);
  Future<void> updatePreferences(Map<String, dynamic> data) =>
      patchMap('preferences', data: data);

  Uri absoluteUri(String? path) {
    if (path == null || path.isEmpty) return Uri();
    final parsed = Uri.tryParse(path);
    if (parsed?.hasScheme == true) return parsed!;
    return Uri.parse(
      _serverRoot!,
    ).resolve(path.startsWith('/') ? path.substring(1) : path);
  }

  Uri streamUri(VideoRecord video, {bool proxy = false}) {
    final path = video.playbackUrl?.isNotEmpty == true
        ? video.playbackUrl!
        : '/api/v1/videos/${video.id}/stream';
    final uri = absoluteUri(path);
    return proxy
        ? uri.replace(
            queryParameters: {...uri.queryParameters, 'mode': 'proxy'},
          )
        : uri;
  }

  Uri thumbnailUri(String? path) => absoluteUri(path);

  Future<DirectAccessManifest> createDirectAccess(
    String videoId, {
    required String purpose,
  }) async {
    final data = await requestDirectAccessWithCompatibility(
      getRequest: () =>
          getMap('videos/$videoId/direct-access', query: {'purpose': purpose}),
      postRequest: () =>
          postMap('videos/$videoId/direct-access', data: {'purpose': purpose}),
    );
    try {
      return DirectAccessManifest.fromJson(data);
    } on FormatException catch (error) {
      throw ApiException('服务器返回了无效的直连信息：${error.message}');
    }
  }

  Future<dynamic> getDynamic(String path, {Map<String, dynamic>? query}) async {
    _requireConfigured();
    try {
      final response = await _bounded(
        (cancelToken) => _dio.get<dynamic>(
          '$_apiRoot/$path',
          queryParameters: query,
          cancelToken: cancelToken,
        ),
      );
      return response.data;
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  /// Runs a JSON request with a hard ceiling.
  ///
  /// dio's own timeouts do not cover a request that stalls at the TCP layer
  /// after being handed to the kernel: `receiveTimeout` only measures the gap
  /// *between* response chunks, so on a lossy path a small GET can sit in the
  /// retransmit queue forever with no error, no retry and nothing the user can
  /// act on.  Bounding it turns that hang into a retryable failure.
  Future<T> _bounded<T>(Future<T> Function(CancelToken token) send) async {
    final cancelToken = CancelToken();
    try {
      return await send(cancelToken).timeout(requestTimeout);
    } on TimeoutException {
      if (!cancelToken.isCancelled) cancelToken.cancel();
      throw const ApiException(_timeoutMessage);
    }
  }

  static const String _timeoutMessage = '服务器响应超时，请检查网络路径后重试。';

  /// Points the client at [serverUrl] without a login round-trip, for tests.
  @visibleForTesting
  void debugConfigure(String serverUrl) {
    _configure(serverUrl);
    _cookie = 'debug-session';
    _csrf = 'debug-csrf';
  }

  String catalogKey(String path, [Map<String, dynamic>? query]) {
    final keys = (query ?? const <String, dynamic>{}).keys.toList()..sort();
    return '$path?${jsonEncode({for (final key in keys) key: query![key]})}';
  }

  Future<Map<String, dynamic>> catalogMap(
    String path, {
    Map<String, dynamic>? query,
    bool force = false,
  }) => catalogMemory.read(
    catalogKey(path, query),
    () => getMap(path, query: query),
    force: force,
    count: (value) =>
        value['videos'] is List ? (value['videos'] as List).length : 1,
  );
  Future<List<Map<String, dynamic>>> catalogList(
    String path, {
    Map<String, dynamic>? query,
    bool force = false,
  }) => catalogMemory
      .read(
        catalogKey(path, query),
        () => getList(path, query: query),
        force: force,
        count: (value) => value.length,
      )
      .then(
        (items) => path == 'videos'
            ? items
                  .where(
                    (item) =>
                        !catalogMemory.removedVideoIds.contains(item['id']),
                  )
                  .toList()
            : items,
      );

  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async => _requireMap(await getDynamic(path, query: query), path);
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async => _requireList(await getDynamic(path, query: query), path);

  /// Coerces an HTTP body to JSON, reporting a non-JSON body explicitly.
  ///
  /// `asJsonMap` throws a bare `FormatException` for an HTML error page and
  /// silently returns `{}` for other shapes, which hides the real cause.
  static Map<String, dynamic> _requireMap(dynamic value, String path) {
    if (value is Map) return asJsonMap(value);
    if (value is! String || value.trimLeft().startsWith('<')) {
      throw ApiResponseFormatException(_nonJsonMessage(path, value));
    }
    try {
      return asJsonMap(value);
    } on Object {
      throw ApiResponseFormatException(_nonJsonMessage(path, value));
    }
  }

  static List<Map<String, dynamic>> _requireList(dynamic value, String path) {
    if (value is List || value is Map) return asJsonList(value);
    if (value is! String || value.trimLeft().startsWith('<')) {
      throw ApiResponseFormatException(_nonJsonMessage(path, value));
    }
    try {
      return asJsonList(jsonDecode(value));
    } on Object {
      throw ApiResponseFormatException(_nonJsonMessage(path, value));
    }
  }

  static String _nonJsonMessage(String path, dynamic value) {
    final preview = value is String
        ? value.trimLeft().split('\n').first
        : '${value.runtimeType}';
    final clipped = preview.length > 60
        ? '${preview.substring(0, 60)}…'
        : preview;
    return '服务器返回了非 JSON 响应（/$path）：$clipped。可能是网关或代理错误页，请检查网络路径。';
  }

  Future<Map<String, dynamic>> postMap(String path, {Object? data}) =>
      _write('POST', path, data);
  Future<Map<String, dynamic>> patchMap(String path, {Object? data}) =>
      _write('PATCH', path, data);
  Future<Map<String, dynamic>> putMap(String path, {Object? data}) =>
      _write('PUT', path, data);

  Future<Map<String, dynamic>> _write(
    String method,
    String path,
    Object? data,
  ) async {
    _requireConfigured();
    try {
      final response = await _bounded(
        (cancelToken) => _dio.request<dynamic>(
          '$_apiRoot/$path',
          data: data,
          cancelToken: cancelToken,
          options: Options(method: method),
        ),
      );
      final result = _requireMap(response.data, path);
      if (path == 'preferences') {
        final key = catalogKey('preferences');
        final old = catalogMemory.peek<Map<String, dynamic>>(key);
        if (old != null && data is Map<String, dynamic>) {
          catalogMemory.store(key, {...old, ...data});
        } else {
          catalogMemory.invalidate((entry) => entry == key);
        }
      } else if (path.endsWith('/state') &&
          data is Map<String, dynamic> &&
          (data.containsKey('favorited') || data.containsKey('rating'))) {
        catalogMemory.updateVideo(path.split('/')[1], data, data);
        catalogMemory.invalidate((key) => !key.startsWith('preferences?'));
      } else if (path.endsWith('/metadata') ||
          path.startsWith('collections/') ||
          path.startsWith('people/') ||
          path.startsWith('tags/') ||
          path == 'tags' ||
          path.startsWith('tag-groups') ||
          path == 'collections' ||
          path == 'videos/tags/bulk' ||
          path == 'tag-suggestions/decide') {
        catalogMemory.invalidate((key) => !key.startsWith('preferences?'));
      }
      return result;
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<void> delete(String path) async {
    _requireConfigured();
    try {
      await _dio.delete<void>('$_apiRoot/$path');
      final target = path.split('?').first.split('/');
      if (target.length == 2 && target.first == 'videos')
        catalogMemory.removeVideo(target[1]);
      if (target.first == 'collections' || target.first == 'people')
        catalogMemory.invalidate((key) => !key.startsWith('preferences?'));
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Uri _validateServer(String raw) {
    var value = raw.trim();
    if (!value.contains('://')) value = 'http://$value';
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const ApiException('请输入有效的 ImageFind 服务器地址。');
    }
    if (uri.scheme == 'http' && !_isPrivateHost(uri.host)) {
      throw const ApiException(
        '公网地址必须使用 HTTPS；HTTP 只允许局域网、localhost 或 .local 地址。',
      );
    }
    return _cleanUri(uri);
  }

  void _configure(String raw) {
    final uri = _cleanUri(Uri.parse(raw));
    var path = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (path.endsWith('/api/v1')) path = path.substring(0, path.length - 7);
    if (path.endsWith('/api')) path = path.substring(0, path.length - 4);
    _serverRoot = _cleanUri(
      uri.replace(path: path.isEmpty ? '/' : '$path/'),
    ).toString();
    _apiRoot = Uri.parse(
      _serverRoot!,
    ).resolve('api/v1').toString().replaceAll(RegExp(r'/+$'), '');
  }

  void _requireConfigured() {
    if (_apiRoot == null) throw const ApiException('尚未连接 ImageFind 服务器。');
  }

  String? _extractCookie(List<String>? values) {
    if (values == null) return null;
    for (final value in values) {
      final first = value.split(';').first.trim();
      if (first.startsWith('imagefind_session=')) return first;
    }
    return null;
  }

  ApiException _mapError(DioException error, {bool connection = false}) {
    if (error.error is ApiException) return error.error as ApiException;
    if (error.type == DioExceptionType.cancel) {
      return const ApiException('请求已取消。', statusCode: 499);
    }
    final status = error.response?.statusCode;
    final data = error.response?.data;
    String? detail;
    if (data is Map) {
      final raw = data['detail'] ?? data['message'];
      detail = raw is Map
          ? raw['message']?.toString() ?? jsonEncode(raw)
          : raw?.toString();
    }
    if (detail?.isNotEmpty == true)
      return ApiException(detail!, statusCode: status);
    if (status == 401)
      return const ApiException('登录已失效，请重新登录。', statusCode: 401);
    if (status == 403)
      return const ApiException('当前操作未通过安全校验，请重新登录后再试。', statusCode: 403);
    if (status == 429)
      return const ApiException('登录尝试过于频繁，请稍后再试。', statusCode: 429);
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return const ApiException('连接超时，请确认 NAS 在线且地址可从当前网络访问。');
    }
    if (connection || error.type == DioExceptionType.connectionError) {
      return const ApiException('无法连接服务器，请检查地址、网络和 HTTPS 证书。');
    }
    return ApiException(
      '请求失败${status == null ? '' : '（HTTP $status）'}，请稍后重试。',
      statusCode: status,
    );
  }

  bool _isPrivateHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower.endsWith('.local')) return true;
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return false;
    final parts = host.split('.').map(int.parse).toList();
    return parts[0] == 10 ||
        parts[0] == 127 ||
        (parts[0] == 192 && parts[1] == 168) ||
        (parts[0] == 172 && parts[1] >= 16 && parts[1] <= 31);
  }

  static Uri _cleanUri(Uri uri) => Uri(
    scheme: uri.scheme,
    userInfo: uri.userInfo,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  );
}
