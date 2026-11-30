import 'dart:async';
import 'upload_api.dart';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'download_validation.dart';

import 'package:dio/dio.dart';
import 'package:sodium_libs/sodium_libs.dart';

class DirectMediaException implements Exception {
  const DirectMediaException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

class DirectAccessManifest {
  const DirectAccessManifest({
    required this.encoding,
    required this.url,
    required this.headers,
    required this.fileName,
    required this.contentType,
    required this.plaintextSize,
    required this.ciphertextSize,
    this.sha256,
    this.crypt,
  });

  final String encoding;
  final String url;
  final Map<String, String> headers;
  final String fileName;
  final String contentType;
  final int plaintextSize;
  final int ciphertextSize;
  final String? sha256;
  final RcloneCryptParameters? crypt;

  bool get encrypted => encoding == 'rclone-crypt-v1';

  factory DirectAccessManifest.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        headers['${entry.key}'] = '${entry.value}';
      }
    }
    final rawCrypt = json['crypt'];
    final encoding = '${json['encoding'] ?? ''}';
    if (!{'identity', 'rclone-crypt-v1'}.contains(encoding)) {
      throw const FormatException('直连响应使用了不支持的编码');
    }
    final url = Uri.tryParse('${json['url'] ?? ''}');
    if (url == null ||
        !url.hasScheme ||
        !{'http', 'https'}.contains(url.scheme)) {
      throw const FormatException('直连响应缺少有效的云盘地址');
    }
    final crypt = rawCrypt is Map
        ? RcloneCryptParameters.fromJson(Map<String, dynamic>.from(rawCrypt))
        : null;
    if ((encoding == 'rclone-crypt-v1') != (crypt != null)) {
      throw const FormatException('直连响应的加密参数不完整');
    }
    return DirectAccessManifest(
      encoding: encoding,
      url: url.toString(),
      headers: headers,
      fileName: '${json['file_name'] ?? 'video'}',
      contentType: '${json['content_type'] ?? 'application/octet-stream'}',
      plaintextSize: _positiveInt(json['plaintext_size']),
      ciphertextSize: _positiveInt(json['ciphertext_size']),
      sha256: json['sha256']?.toString(),
      crypt: crypt,
    );
  }

  static int _positiveInt(Object? value) {
    final parsed = value is num ? value.toInt() : int.tryParse('$value');
    if (parsed == null || parsed <= 0) {
      throw const FormatException('直连响应缺少有效的文件长度');
    }
    return parsed;
  }
}

class RcloneCryptParameters {
  const RcloneCryptParameters({
    required this.dataKey,
    required this.headerBytes,
    required this.plaintextChunkBytes,
    required this.ciphertextOverheadBytes,
  });

  final Uint8List dataKey;
  final int headerBytes;
  final int plaintextChunkBytes;
  final int ciphertextOverheadBytes;

  int get ciphertextChunkBytes => plaintextChunkBytes + ciphertextOverheadBytes;

  factory RcloneCryptParameters.fromJson(Map<String, dynamic> json) {
    final key = base64Decode('${json['data_key_b64'] ?? ''}');
    if (key.length != 32) throw const FormatException('rclone 内容密钥长度无效');
    final header = int.tryParse('${json['header_bytes']}') ?? 0;
    final chunk = int.tryParse('${json['plaintext_chunk_bytes']}') ?? 0;
    final overhead = int.tryParse('${json['ciphertext_overhead_bytes']}') ?? 0;
    if (header != 32 || chunk != 65536 || overhead != 16) {
      throw const FormatException('服务器返回了不兼容的 rclone 文件格式');
    }
    return RcloneCryptParameters(
      dataKey: Uint8List.fromList(key),
      headerBytes: header,
      plaintextChunkBytes: chunk,
      ciphertextOverheadBytes: overhead,
    );
  }
}

typedef DirectManifestRefresher = Future<DirectAccessManifest> Function();

class DirectCloudReader {
  DirectCloudReader(this.manifest, this.refresh, {this.onPayloadBytes})
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(minutes: 2),
          followRedirects: true,
          maxRedirects: 8,
          validateStatus: (_) => true,
        ),
      );

  DirectAccessManifest manifest;
  final DirectManifestRefresher refresh;
  final void Function(int)? onPayloadBytes;
  final Dio _dio;
  Future<DirectAccessManifest>? _refreshing;
  DirectAccessManifest? _refreshFrom;
  String? responseEtag, responseModified;
  bool _versionObserved = false;

  Future<Uint8List> read(int start, int end) =>
      _read(start, end, mayRefresh: true);

  Future<Uint8List> _read(
    int start,
    int end, {
    required bool mayRefresh,
  }) async {
    if (start < 0 || end < start) throw const DirectMediaException('读取范围无效');
    final requestedManifest = manifest;
    final expected = end - start + 1;
    try {
      final response = await _dio.get<ResponseBody>(
        requestedManifest.url,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            ...requestedManifest.headers,
            HttpHeaders.rangeHeader: 'bytes=$start-$end',
          },
        ),
      );
      final status = response.statusCode ?? 0;
      final completeObject =
          status == HttpStatus.ok &&
          start == 0 &&
          end == manifest.ciphertextSize - 1;
      final range = response.headers.value(HttpHeaders.contentRangeHeader);
      final match = range == null
          ? null
          : RegExp(
              r'^bytes\s+(\d+)-(\d+)/(\d+)$',
              caseSensitive: false,
            ).firstMatch(range.trim());
      final invalidRange =
          status == HttpStatus.partialContent &&
          (match == null ||
              int.tryParse(match.group(1)!) != start ||
              int.tryParse(match.group(2)!) != end ||
              int.tryParse(match.group(3)!) != manifest.ciphertextSize);
      if (mayRefresh &&
          (_refreshFrom == null ||
              identical(requestedManifest, _refreshFrom)) &&
          (invalidRange || {401, 403, 404, 410, 416}.contains(status))) {
        await response.data?.stream.listen((_) {}).cancel();
        _refreshFrom ??= requestedManifest;
        final pending = _refreshing ??= refresh();
        final replacement = await pending;
        if (replacement.ciphertextSize != manifest.ciphertextSize ||
            replacement.plaintextSize != manifest.plaintextSize ||
            replacement.sha256 != manifest.sha256) {
          throw const DirectMediaException('源文件已变化，请重新下载');
        }
        manifest = replacement;
        return _read(start, end, mayRefresh: false);
      }
      if (invalidRange ||
          (!completeObject && status != HttpStatus.partialContent) ||
          response.data == null) {
        await response.data?.stream.listen((_) {}).cancel();
        throw DirectMediaException(
          invalidRange
              ? '云盘返回了错误的 Content-Range'
              : '云盘不支持所需的 Range 直连（HTTP $status）',
          statusCode: status,
        );
      }
      final rawEtag = response.headers.value(HttpHeaders.etagHeader);
      final etag = rawEtag?.startsWith('W/') == true ? null : rawEtag;
      final modified = response.headers.value(HttpHeaders.lastModifiedHeader);
      if (_versionObserved &&
          (responseEtag != etag || responseModified != modified)) {
        throw const DirectMediaException('下载期间源文件发生变化，请重新下载');
      }
      _versionObserved = true;
      responseEtag = etag;
      responseModified = modified;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in response.data!.stream) {
        onPayloadBytes?.call(chunk.length);
        received += chunk.length;
        if (received > expected) {
          throw const DirectMediaException('云盘返回了超出请求范围的数据');
        }
        builder.add(chunk);
      }
      if (received != expected) {
        throw DirectMediaException('云盘读取中断：$received / $expected 字节');
      }
      return builder.takeBytes();
    } on DioException catch (error) {
      throw DirectMediaException(
        error.message ?? '无法连接云盘直链',
        statusCode: error.response?.statusCode,
      );
    }
  }

  void close() => _dio.close(force: true);
}

Uint8List rcloneNonceForBlock(Uint8List initialNonce, int blockIndex) {
  if (initialNonce.length != 24 || blockIndex < 0) {
    throw const DirectMediaException('rclone nonce 参数无效');
  }
  final nonce = Uint8List.fromList(initialNonce);
  var carry = blockIndex;
  var index = 0;
  while (carry > 0 && index < nonce.length) {
    final sum = nonce[index] + (carry & 0xff);
    nonce[index] = sum & 0xff;
    carry = (carry >> 8) + (sum >> 8);
    index++;
  }
  return nonce;
}

class RcloneRangeDecryptor {
  RcloneRangeDecryptor._(
    this.reader,
    this.parameters,
    this._sodium,
    this._key,
    this._initialNonce,
  );

  final DirectCloudReader reader;
  final RcloneCryptParameters parameters;
  final Sodium _sodium;
  final SecureKey _key;
  final Uint8List _initialNonce;
  String get sourceNonce => base64Encode(_initialNonce);
  final LinkedHashMap<int, Uint8List> _cache = LinkedHashMap();
  final Map<int, Future<Uint8List>> _pending = {};
  static const _maxCachedBlocks = 128;
  bool _closed = false;

  int get plaintextSize => reader.manifest.plaintextSize;

  static Future<RcloneRangeDecryptor> create(DirectCloudReader reader) async {
    final parameters = reader.manifest.crypt;
    if (parameters == null) throw const DirectMediaException('直连响应缺少解密参数');
    final sodium = await SodiumInit.init();
    final rawKey = parameters.dataKey;
    final secureKey = sodium.secureCopy(rawKey);
    rawKey.fillRange(0, rawKey.length, 0);
    try {
      final header = await reader.read(0, parameters.headerBytes - 1);
      if (header.length != 32 ||
          ascii.decode(header.sublist(0, 8), allowInvalid: true) !=
              'RCLONE\u0000\u0000') {
        throw const DirectMediaException('云盘文件不是有效的 rclone-crypt 文件');
      }
      return RcloneRangeDecryptor._(
        reader,
        parameters,
        sodium,
        secureKey,
        Uint8List.fromList(header.sublist(8, 32)),
      );
    } catch (_) {
      secureKey.dispose();
      reader.close();
      rethrow;
    }
  }

  Future<Uint8List> _block(int index) {
    if (_closed) throw const DirectMediaException('播放会话已关闭');
    final cached = _cache.remove(index);
    if (cached != null) {
      _cache[index] = cached;
      return Future.value(cached);
    }
    return _pending.putIfAbsent(index, () async {
      try {
        final plainStart = index * parameters.plaintextChunkBytes;
        final plainLength = min(
          parameters.plaintextChunkBytes,
          plaintextSize - plainStart,
        );
        if (plainLength <= 0) throw const DirectMediaException('读取位置超过文件结尾');
        final cipherStart =
            parameters.headerBytes + index * parameters.ciphertextChunkBytes;
        // Fetch eight adjacent crypt blocks per request. One HTTP round trip
        // per 64 KiB block cannot sustain normal video bitrates on WAN links.
        final lastIndex = min(
          index + 7,
          (plaintextSize - 1) ~/ parameters.plaintextChunkBytes,
        );
        final lastLength = min(
          parameters.plaintextChunkBytes,
          plaintextSize - lastIndex * parameters.plaintextChunkBytes,
        );
        final cipherEnd =
            parameters.headerBytes +
            lastIndex * parameters.ciphertextChunkBytes +
            lastLength +
            parameters.ciphertextOverheadBytes -
            1;
        final cipher = await reader.read(cipherStart, cipherEnd);
        if (_closed) throw const DirectMediaException('播放会话已关闭');
        try {
          Uint8List? firstPlain;
          for (var block = index; block <= lastIndex; block++) {
            final length = min(
              parameters.plaintextChunkBytes,
              plaintextSize - block * parameters.plaintextChunkBytes,
            );
            final offset = (block - index) * parameters.ciphertextChunkBytes;
            final plain = _sodium.crypto.secretBox.openEasy(
              cipherText: Uint8List.sublistView(
                cipher,
                offset,
                offset + length + parameters.ciphertextOverheadBytes,
              ),
              nonce: rcloneNonceForBlock(_initialNonce, block),
              key: _key,
            );
            if (block == index) firstPlain = plain;
            _cache[block] = plain;
          }
          while (_cache.length > _maxCachedBlocks) {
            final removed = _cache.remove(_cache.keys.first);
            removed?.fillRange(0, removed.length, 0);
          }
          return firstPlain!;
        } catch (_) {
          throw const DirectMediaException('rclone 数据块认证失败，文件或密钥可能已损坏');
        }
      } finally {
        _pending.remove(index);
      }
    });
  }

  Future<Uint8List> read(int start, int end) async {
    if (start < 0 || end < start || end >= plaintextSize) {
      throw const DirectMediaException('明文读取范围无效');
    }
    final builder = BytesBuilder(copy: false);
    final first = start ~/ parameters.plaintextChunkBytes;
    final last = end ~/ parameters.plaintextChunkBytes;
    for (var index = first; index <= last; index++) {
      final block = await _block(index);
      final blockStart = index * parameters.plaintextChunkBytes;
      final left = max(0, start - blockStart);
      final right = min(block.length, end - blockStart + 1);
      // Own this slice: concurrent seek reads may evict and zero cached blocks.
      builder.add(Uint8List.fromList(block.sublist(left, right)));
    }
    return builder.takeBytes();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final block in _cache.values) {
      block.fillRange(0, block.length, 0);
    }
    _cache.clear();
    _initialNonce.fillRange(0, _initialNonce.length, 0);
    _key.dispose();
    reader.close();
  }
}

class DirectPlaybackSession {
  DirectPlaybackSession._(this._server, this._decryptor, this.uri);

  final HttpServer _server;
  final RcloneRangeDecryptor _decryptor;
  final Uri uri;
  bool _closed = false;

  static Future<DirectPlaybackSession> start({
    required DirectAccessManifest manifest,
    required DirectManifestRefresher refresh,
  }) async {
    final reader = DirectCloudReader(manifest, refresh);
    final decryptor = await RcloneRangeDecryptor.create(reader);
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    } catch (_) {
      decryptor.close();
      rethrow;
    }
    final random = Random.secure();
    final token = base64Url
        .encode(List<int>.generate(24, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    late final DirectPlaybackSession session;
    session = DirectPlaybackSession._(
      server,
      decryptor,
      Uri.parse('http://127.0.0.1:${server.port}/$token/media'),
    );
    unawaited(session._serve('/$token/media'));
    return session;
  }

  Future<void> _serve(String path) async {
    await for (final request in _server) {
      if (request.uri.path != path ||
          !{'GET', 'HEAD'}.contains(request.method)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        continue;
      }
      // A demuxer may open the end of a file while the first range is still
      // streaming. Serial handling deadlocks seeking and MP4 metadata reads.
      unawaited(_handle(request).catchError((Object _) {}));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final size = _decryptor.plaintextSize;
    var start = 0;
    var end = size - 1;
    var partial = false;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null && range.startsWith('bytes=')) {
      try {
        final value = range.substring(6);
        final separator = value.indexOf('-');
        if (separator < 0) throw const FormatException();
        final parts = [
          value.substring(0, separator),
          value.substring(separator + 1),
        ];
        if (parts[0].isEmpty) {
          final suffix = int.parse(parts[1]);
          start = max(0, size - suffix);
        } else {
          start = int.parse(parts[0]);
          end = parts[1].isEmpty
              ? size - 1
              : min(size - 1, int.parse(parts[1]));
        }
        if (start < 0 || start > end || start >= size)
          throw const FormatException();
        partial = true;
      } catch (_) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$size',
        );
        await request.response.close();
        return;
      }
    }
    final response = request.response;
    response.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(
        HttpHeaders.contentTypeHeader,
        _decryptor.reader.manifest.contentType,
      )
      ..set(HttpHeaders.contentLengthHeader, end - start + 1)
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    if (partial) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$size',
      );
    }
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    try {
      const window = 512 * 1024;
      var cursor = start;
      while (!_closed && cursor <= end) {
        final windowEnd = min(end, cursor + window - 1);
        response.add(await _decryptor.read(cursor, windowEnd));
        await response.flush();
        cursor = windowEnd + 1;
      }
    } catch (_) {
      await response.close();
      return;
    }
    await response.close();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _server.close(force: true);
    _decryptor.close();
  }
}

Future<void> downloadDirectMedia({
  required DirectAccessManifest manifest,
  required DirectManifestRefresher refresh,
  required String partialPath,
  required int offset,
  void Function(int received, int? total)? onProgress,
  UploadCancellationToken? cancelled,
  void Function(int)? onPayloadBytes,
}) async {
  final reader = DirectCloudReader(
    manifest,
    refresh,
    onPayloadBytes: onPayloadBytes,
  );
  cancelled?.onCancel(reader.close);
  RcloneRangeDecryptor? decryptor;
  RandomAccessFile? output;
  try {
    if (cancelled?.isCancelled == true) throw const UploadPaused();
    var start = offset.clamp(0, manifest.plaintextSize);
    if (manifest.encrypted) {
      decryptor = await RcloneRangeDecryptor.create(reader);
      start = start ~/ 65536 * 65536;
    }
    if (decryptor == null)
      await reader.read(0, min(31, manifest.ciphertextSize - 1));
    final same = await checkpointDownloadSource(partialPath, {
      'encoding': manifest.encoding,
      'length': manifest.plaintextSize,
      'etag': reader.responseEtag,
      'modified': reader.responseModified,
      'sha256': manifest.sha256,
      'nonce': decryptor?.sourceNonce,
    });
    if (start > 0 && !same) start = 0;
    final file = File(partialPath);
    output = await file.open(mode: FileMode.append);
    await output.truncate(start);
    await output.setPosition(start);
    onProgress?.call(start, manifest.plaintextSize);
    const window = 1024 * 1024;
    var cursor = start;
    while (cursor < manifest.plaintextSize) {
      if (cancelled?.isCancelled == true) throw const UploadPaused();
      final end = min(manifest.plaintextSize - 1, cursor + window - 1);
      final bytes = decryptor != null
          ? await decryptor.read(cursor, end)
          : await reader.read(cursor, end);
      await output.writeFrom(bytes);
      cursor += bytes.length;
      onProgress?.call(cursor, manifest.plaintextSize);
    }
    await output.flush();
    if (manifest.sha256?.isNotEmpty == true) {
      await output.close();
      output = null;
      final digest = await Isolate.run(
        () async =>
            (await sha256.bind(File(partialPath).openRead()).first).toString(),
      );
      if (digest != manifest.sha256) {
        await File(partialPath).writeAsBytes(const [], flush: true);
        throw const DirectMediaException('下载内容 SHA-256 校验失败，请重试');
      }
    }
  } catch (_) {
    if (cancelled?.isCancelled == true) throw const UploadPaused();
    rethrow;
  } finally {
    await output?.close();
    if (decryptor != null) {
      decryptor.close();
    } else {
      reader.close();
    }
  }
}
