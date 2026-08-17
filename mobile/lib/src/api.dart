import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'models.dart';

class ApiException implements Exception {
  const ApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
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

class ImageFindApi {
  ImageFindApi(this._storage) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (_cookie?.isNotEmpty == true)
            options.headers[HttpHeaders.cookieHeader] = _cookie;
          if (!{
                'GET',
                'HEAD',
                'OPTIONS',
              }.contains(options.method.toUpperCase()) &&
              _csrf?.isNotEmpty == true) {
            options.headers['X-CSRF-Token'] = _csrf;
          }
          handler.next(options);
        },
        onError: (error, handler) => handler.next(error),
      ),
    );
  }

  static const _serverKey = 'imagefind.server';
  static const _cookieKey = 'imagefind.session.cookie';
  static const _csrfKey = 'imagefind.session.csrf';
  final FlutterSecureStorage _storage;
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

  String? get serverRoot => _serverRoot;
  bool get isConfigured => _apiRoot != null;
  Map<String, String> get mediaHeaders => _cookie?.isNotEmpty == true
      ? {HttpHeaders.cookieHeader: _cookie!}
      : const {};

  Future<bool> restore() async {
    final server = await _storage.read(key: _serverKey);
    if (server == null || server.isEmpty) return false;
    _configure(server);
    _cookie = await _storage.read(key: _cookieKey);
    _csrf = await _storage.read(key: _csrfKey);
    return _cookie?.isNotEmpty == true;
  }

  Future<ServerStatus> connect(String rawUrl) async {
    final uri = _validateServer(rawUrl);
    _configure(uri.toString());
    try {
      final response = await _dio.get<Map<String, dynamic>>('$_apiRoot/status');
      final status = ServerStatus.fromJson(response.data ?? const {});
      if (status.accessMode != 'direct') {
        throw const ApiException(
          '这是 fnOS 网关专属地址。请在 ImageFind 设置中开启直接 Web/API 访问后，填写直连地址。',
        );
      }
      await _storage.write(key: _serverKey, value: _serverRoot);
      return status;
    } on DioException catch (error) {
      throw _mapError(error, connection: true);
    }
  }

  Future<void> login(
    String password, {
    bool setup = false,
    bool remember = true,
  }) async {
    _requireConfigured();
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '$_apiRoot/${setup ? 'setup' : 'auth/login'}',
        data: {'password': password, 'remember_device': remember},
      );
      final data = response.data ?? const {};
      _csrf = data['csrf_token']?.toString();
      _cookie = _extractCookie(response.headers.map['set-cookie']);
      if (_cookie == null || _csrf == null)
        throw const ApiException('服务器未返回有效会话，请检查反向代理 Cookie 配置。');
      await _storage.write(key: _cookieKey, value: _cookie);
      await _storage.write(key: _csrfKey, value: _csrf);
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<bool> verifySession() async {
    if (_apiRoot == null || _cookie == null) return false;
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '$_apiRoot/auth/me',
      );
      final csrf = response.data?['csrf']?.toString();
      if (csrf?.isNotEmpty == true) {
        _csrf = csrf;
        await _storage.write(key: _csrfKey, value: csrf);
      }
      return response.data?['authenticated'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> logout() async {
    try {
      if (_apiRoot != null && _cookie != null)
        await _dio.post<void>('$_apiRoot/auth/logout');
    } catch (_) {
      // Local session must still be cleared if the server is unavailable.
    }
    _cookie = null;
    _csrf = null;
    await _storage.delete(key: _cookieKey);
    await _storage.delete(key: _csrfKey);
  }

  Future<HomeFeed> home() async => HomeFeed.fromJson(await getMap('home'));
  Future<List<VideoRecord>> videos({Map<String, dynamic>? query}) async =>
      (await getList(
        'videos',
        query: query,
      )).map(VideoRecord.fromJson).toList();
  Future<List<CollectionRecord>> collections() async =>
      (await getList('collections')).map(CollectionRecord.fromJson).toList();
  Future<List<PersonRecord>> people() async =>
      (await getList('people')).map(PersonRecord.fromJson).toList();

  Future<List<SearchHit>> search(String text, {String? imageId}) async {
    final data = await postMap(
      'search',
      data: {
        'text': text.trim().isEmpty ? null : text.trim(),
        'image_id': imageId,
        'limit': 60,
      },
    );
    final raw = data['items'] ?? data['results'] ?? data['hits'] ?? const [];
    return asJsonList(raw).map(SearchHit.fromJson).toList();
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

  Future<List<Map<String, dynamic>>> writableSources() async =>
      (await getList('sources'))
          .where(
            (item) => item['writable'] == true || item['read_only'] != true,
          )
          .toList();

  Future<String> uploadVideoFile({
    required String path,
    required String filename,
    required int sizeBytes,
    required String sourceId,
    String relativePath = '',
    void Function(String uploadId)? onCreated,
    void Function(int sent, int total)? onProgress,
  }) async {
    final created = await postMap(
      'uploads',
      data: {
        'source_id': sourceId,
        'relative_path': relativePath,
        'filename': filename,
        'size_bytes': sizeBytes,
        'conflict': 'rename',
      },
    );
    final uploadId = '${created['id'] ?? ''}';
    if (uploadId.isEmpty) throw const ApiException('服务器未能创建上传任务。');
    onCreated?.call(uploadId);
    await _sendUploadChunks(
      uploadId: uploadId,
      path: path,
      sizeBytes: sizeBytes,
      chunkSize: _asPositiveInt(created['chunk_size'], 4 * 1024 * 1024),
      received: _intSet(created['received_chunks']),
      onProgress: onProgress,
    );
    return uploadId;
  }

  Future<void> resumeVideoUpload({
    required String uploadId,
    required String path,
    required int sizeBytes,
    void Function(int sent, int total)? onProgress,
  }) async {
    final rows = await getList('uploads');
    final upload = rows
        .where((item) => '${item['id']}' == uploadId)
        .firstOrNull;
    if (upload == null) {
      throw const ApiException('服务器上的上传任务已过期，请重新选择视频。');
    }
    if ('${upload['status']}' != 'receiving') {
      throw ApiException('当前任务状态为 ${upload['status']}，不能继续上传分块。');
    }
    await _sendUploadChunks(
      uploadId: uploadId,
      path: path,
      sizeBytes: sizeBytes,
      chunkSize: _asPositiveInt(upload['chunk_size'], 4 * 1024 * 1024),
      received: _intSet(upload['received_chunks']),
      onProgress: onProgress,
    );
  }

  Future<void> _sendUploadChunks({
    required String uploadId,
    required String path,
    required int sizeBytes,
    required int chunkSize,
    required Set<int> received,
    void Function(int sent, int total)? onProgress,
  }) async {
    _requireConfigured();
    final file = File(path);
    if (!await file.exists() || await file.length() != sizeBytes) {
      throw const ApiException('所选视频已移动或大小发生变化，请重新选择。');
    }
    var sent = received.fold<int>(0, (sum, index) {
      final start = index * chunkSize;
      return sum + (sizeBytes - start).clamp(0, chunkSize);
    });
    onProgress?.call(sent, sizeBytes);
    final handle = await file.open();
    try {
      for (final chunk in pendingUploadChunks(
        sizeBytes: sizeBytes,
        chunkSize: chunkSize,
        received: received,
      )) {
        await handle.setPosition(chunk.offset);
        final bytes = await handle.read(chunk.length);
        if (bytes.length != chunk.length) {
          throw const ApiException('读取视频分块失败。');
        }
        try {
          await _dio.put<Map<String, dynamic>>(
            '$_apiRoot/uploads/$uploadId/chunks/${chunk.index}',
            data: Stream<Uint8List>.value(Uint8List.fromList(bytes)),
            options: Options(
              contentType: 'application/octet-stream',
              headers: {HttpHeaders.contentLengthHeader: chunk.length},
              sendTimeout: const Duration(minutes: 10),
            ),
          );
        } on DioException catch (error) {
          throw _mapError(error);
        }
        sent += chunk.length;
        onProgress?.call(sent, sizeBytes);
      }
      final completed = await postMap('uploads/$uploadId/complete');
      final missing = _intSet(completed['missing_chunks']);
      if (missing.isNotEmpty) {
        throw ApiException('仍有 ${missing.length} 个分块未上传，请重试。');
      }
    } finally {
      await handle.close();
    }
  }

  Future<void> downloadVideoToFile({
    required VideoRecord video,
    required String partialPath,
    required int offset,
    void Function(int received, int? total)? onProgress,
  }) async {
    _requireConfigured();
    final path = video.downloadUrl?.isNotEmpty == true
        ? video.downloadUrl!
        : '/api/v1/videos/${video.id}/download';
    final uri = absoluteUri(path);
    try {
      final response = await _dio.get<ResponseBody>(
        uri.toString(),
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
      final sink = File(
        partialPath,
      ).openWrite(mode: append ? FileMode.append : FileMode.write);
      var received = start;
      try {
        await for (final chunk in response.data!.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (total != null && received < total) {
        throw ApiException('下载中断：已接收 $received / $total 字节。');
      }
    } on DioException catch (error) {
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

  Future<List<TranscriptLine>> transcript(String videoId) async {
    final data = await getDynamic('videos/$videoId/transcript');
    final raw = data is Map ? data['segments'] ?? data['items'] : data;
    return asJsonList(raw).map(TranscriptLine.fromJson).toList();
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

  Future<dynamic> getDynamic(String path, {Map<String, dynamic>? query}) async {
    _requireConfigured();
    try {
      final response = await _dio.get<dynamic>(
        '$_apiRoot/$path',
        queryParameters: query,
      );
      return response.data;
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async => asJsonMap(await getDynamic(path, query: query));
  Future<List<Map<String, dynamic>>> getList(
    String path, {
    Map<String, dynamic>? query,
  }) async => asJsonList(await getDynamic(path, query: query));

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
      final response = await _dio.request<dynamic>(
        '$_apiRoot/$path',
        data: data,
        options: Options(method: method),
      );
      return asJsonMap(response.data);
    } on DioException catch (error) {
      throw _mapError(error);
    }
  }

  Future<void> delete(String path) async {
    _requireConfigured();
    try {
      await _dio.delete<void>('$_apiRoot/$path');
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

  static int _asPositiveInt(dynamic value, int fallback) {
    final parsed = value is int ? value : int.tryParse('$value');
    return parsed != null && parsed > 0 ? parsed : fallback;
  }

  static Set<int> _intSet(dynamic value) => value is List
      ? value.map((item) => int.tryParse('$item')).whereType<int>().toSet()
      : <int>{};

  static Uri _cleanUri(Uri uri) => Uri(
    scheme: uri.scheme,
    userInfo: uri.userInfo,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  );
}
