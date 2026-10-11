import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'direct_media.dart';
import 'download_validation.dart';
import 'models.dart';
import 'upload_api.dart';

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

  String? get serverRoot => _serverRoot;
  bool get isConfigured => _apiRoot != null;
  // Direct mode currently has one administrator account per server. Cookies
  // rotate on login, and must never be used as the durable account identity.
  Map<String, dynamic> get transferSession => {
    'server': _serverRoot,
    'cookie': _cookie,
    'csrf': _csrf,
    'account': 'admin',
  };

  void useTransferSession(Map<String, dynamic> session) {
    _configure('${session['server']}');
    _cookie = session['cookie'] as String?;
    _csrf = session['csrf'] as String?;
  }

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
  Future<VideoRecord> video(String videoId) async =>
      VideoRecord.fromJson(await getMap('videos/$videoId'));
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
      return _requireMap(response.data, path);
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
