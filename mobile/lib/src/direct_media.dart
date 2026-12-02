import 'playback_cache.dart';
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
import 'package:flutter/foundation.dart';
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
  DirectCloudReader(
    this.manifest,
    this.refresh, {
    this.playback = false,
    this.cache,
  }) : _dio = Dio(
         BaseOptions(
           connectTimeout: const Duration(seconds: 15),
           receiveTimeout: playback
               ? const Duration(seconds: 15)
               : const Duration(minutes: 2),
           followRedirects: true,
           maxRedirects: 8,
           validateStatus: (_) => true,
         ),
       );

  DirectAccessManifest manifest;
  final bool playback;
  final PlaybackRangeCache? cache;
  bool _measured = false;
  final DirectManifestRefresher refresh;
  final Dio _dio;
  Future<DirectAccessManifest>? _refreshing;
  DirectAccessManifest? _refreshFrom;
  String? responseEtag, responseModified;
  bool _versionObserved = false;
  Future<void>? _cacheValidation;
  bool _cacheAvailable = true;

  Future<Uint8List> read(int start, int end, {CancelToken? cancel}) async {
    if (cache != null) {
      await (_cacheValidation ??= _validateCache(cancel));
    }
    return (_cacheAvailable ? cache : null)?.read(
          start,
          end,
          (a, b) => _read(a, b, mayRefresh: true, cancel: cancel),
        ) ??
        _read(start, end, mayRefresh: true, cancel: cancel);
  }

  Future<void> _validateCache(CancelToken? cancel) async {
    // A one-byte upstream probe validates existing prepared blocks even when
    // the decoder initially requests only cached data.
    await _read(0, 0, mayRefresh: true, cancel: cancel);
    try {
      await cache!.validateVersion(
        responseEtag,
        responseModified,
        manifest.sha256,
      );
    } on FileSystemException {
      _cacheAvailable = false;
    }
  }

  Future<Uint8List> _read(
    int start,
    int end, {
    required bool mayRefresh,
    CancelToken? cancel,
  }) async {
    if (start < 0 || end < start) throw const DirectMediaException('读取范围无效');
    final requestedManifest = manifest;
    final expected = end - start + 1;
    final clock = Stopwatch()..start();
    final requestCancel = cancel ?? (playback ? CancelToken() : null);
    try {
      final request = _dio.get<ResponseBody>(
        requestedManifest.url,
        cancelToken: requestCancel,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            ...requestedManifest.headers,
            HttpHeaders.rangeHeader: 'bytes=$start-$end',
          },
        ),
      );
      final response = playback
          ? await request.timeout(
              const Duration(seconds: 15),
              onTimeout: () {
                requestCancel?.cancel();
                throw TimeoutException('Range response headers');
              },
            )
          : await request;
      final headersAt = clock.elapsedMilliseconds;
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
        return _read(start, end, mayRefresh: false, cancel: cancel);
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
      int? firstByteAt;
      final stream = response.data!.stream;
      await for (final chunk
          in playback ? stream.timeout(const Duration(seconds: 15)) : stream) {
        if (chunk.isNotEmpty) firstByteAt ??= clock.elapsedMilliseconds;
        received += chunk.length;
        if (received > expected) {
          throw const DirectMediaException('云盘返回了超出请求范围的数据');
        }
        builder.add(chunk);
      }
      if (received != expected) {
        throw DirectMediaException('云盘读取中断：$received / $expected 字节');
      }
      if (playback && !_measured) {
        _measured = true;
        debugPrint(
          'playback_range headers_ms=$headersAt first_byte_ms=$firstByteAt bytes=$received',
        );
      }
      return builder.takeBytes();
    } on TimeoutException {
      requestCancel?.cancel();
      throw const DirectMediaException('云盘 15 秒未返回数据，请重试或切换中转');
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

class PlaybackReadCancellation {
  final _events = StreamController<void>.broadcast(sync: true);
  bool cancelled = false;
  void cancel() {
    if (cancelled) return;
    cancelled = true;
    _events.add(null);
    unawaited(_events.close());
  }
}

class _PendingCryptRead {
  final token = CancelToken();
  late final Future<Map<int, Uint8List>> result;
  int consumers = 0;
}

/// Bounds network windows without serializing MP4 head/tail discovery.
class PlaybackReadGate {
  int active = 0, peak = 0;
  final _waiters = <Completer<void>>[];
  Future<T> run<T>(CancelToken cancel, Future<T> Function() work) async {
    while (active >= 2) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      try {
        await Future.any([
          waiter.future,
          cancel.whenCancel.then<void>(
            (_) => throw const DirectMediaException('播放读取已取消'),
          ),
        ]);
      } finally {
        _waiters.remove(waiter);
      }
    }
    if (cancel.isCancelled) throw const DirectMediaException('播放读取已取消');
    active++;
    peak = max(peak, active);
    try {
      return await work();
    } finally {
      active--;
      for (final waiter in List<Completer<void>>.from(_waiters)) {
        if (!waiter.isCompleted) waiter.complete();
      }
    }
  }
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
  final Map<int, _PendingCryptRead> _pending = {};
  final gate = PlaybackReadGate();
  int cacheHits = 0, mergedReads = 0, upstreamReads = 0;
  static const _maxCachedBlocks = 128;
  bool _closed = false;

  int get plaintextSize => reader.manifest.plaintextSize;

  static Future<RcloneRangeDecryptor> create(
    DirectCloudReader reader, {
    Sodium? sodiumInstance,
  }) async {
    final parameters = reader.manifest.crypt;
    if (parameters == null) throw const DirectMediaException('直连响应缺少解密参数');
    final sodium = sodiumInstance ?? await SodiumInit.init();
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

  Future<Uint8List> _block(int index, PlaybackReadCancellation? cancel) async {
    if (_closed || cancel?.cancelled == true) {
      throw const DirectMediaException('播放读取已取消');
    }
    final cached = _cache.remove(index);
    if (cached != null) {
      cacheHits++;
      _cache[index] = cached;
      return Uint8List.fromList(cached);
    }
    final first = index - index % 8;
    var entry = _pending[first];
    if (entry == null || entry.token.isCancelled) {
      final next = _PendingCryptRead();
      _pending[first] = next;
      next.result = _loadWindow(first, next.token).whenComplete(() {
        if (identical(_pending[first], next)) _pending.remove(first);
      });
      entry = next;
    }
    if (entry.consumers > 0) mergedReads++;
    final shared = entry;
    shared.consumers++;
    StreamSubscription<void>? subscription;
    try {
      final interrupted = Completer<Map<int, Uint8List>>();
      if (cancel != null) {
        subscription = cancel._events.stream.listen((_) {
          interrupted.completeError(const DirectMediaException('播放读取已取消'));
        });
      }
      final blocks = subscription == null
          ? await shared.result
          : await Future.any([shared.result, interrupted.future]);
      return Uint8List.fromList(blocks[index]!);
    } finally {
      unawaited(subscription?.cancel());
      shared.consumers--;
      if (shared.consumers == 0 && identical(_pending[first], shared))
        shared.token.cancel();
    }
  }

  Future<Map<int, Uint8List>> _loadWindow(int first, CancelToken cancel) async {
    final chunk = parameters.plaintextChunkBytes;
    final last = min(first + 7, (plaintextSize - 1) ~/ chunk);
    final cipherStart =
        parameters.headerBytes + first * parameters.ciphertextChunkBytes;
    final cipherEnd =
        parameters.headerBytes +
        last * parameters.ciphertextChunkBytes +
        min(chunk, plaintextSize - last * chunk) +
        parameters.ciphertextOverheadBytes -
        1;
    final cipher = await gate.run(cancel, () {
      upstreamReads++;
      return reader.read(cipherStart, cipherEnd.toInt(), cancel: cancel);
    });
    if (_closed || cancel.isCancelled)
      throw const DirectMediaException('播放读取已取消');
    final blocks = <int, Uint8List>{};
    try {
      for (var block = first; block <= last; block++) {
        final offset = (block - first) * parameters.ciphertextChunkBytes;
        final length = min(chunk, plaintextSize - block * chunk);
        blocks[block] = _sodium.crypto.secretBox.openEasy(
          cipherText: Uint8List.sublistView(
            cipher,
            offset,
            offset + length + parameters.ciphertextOverheadBytes,
          ),
          nonce: rcloneNonceForBlock(_initialNonce, block),
          key: _key,
        );
      }
    } catch (_) {
      for (final block in blocks.values) {
        block.fillRange(0, block.length, 0);
      }
      throw const DirectMediaException('rclone 数据块认证失败，文件或密钥可能已损坏');
    }
    // Keep separate ownership for in-flight consumers and the evictable cache.
    for (final entry in blocks.entries) {
      final replaced = _cache.remove(entry.key);
      replaced?.fillRange(0, replaced.length, 0);
      _cache[entry.key] = Uint8List.fromList(entry.value);
    }
    while (_cache.length > _maxCachedBlocks) {
      final removed = _cache.remove(_cache.keys.first);
      removed?.fillRange(0, removed.length, 0);
    }
    return blocks;
  }

  Future<Uint8List> read(
    int start,
    int end, {
    PlaybackReadCancellation? cancel,
  }) async {
    if (start < 0 || end < start || end >= plaintextSize) {
      throw const DirectMediaException('明文读取范围无效');
    }
    final builder = BytesBuilder(copy: false);
    final first = start ~/ parameters.plaintextChunkBytes;
    final last = end ~/ parameters.plaintextChunkBytes;
    for (var index = first; index <= last; index++) {
      final block = await _block(index, cancel);
      final blockStart = index * parameters.plaintextChunkBytes;
      final left = max(0, start - blockStart);
      final right = min(block.length, end - blockStart + 1);
      // Own this slice: concurrent seek reads may evict and zero cached blocks.
      builder.add(
        Uint8List.fromList(Uint8List.sublistView(block, left, right)),
      );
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
    for (final pending in _pending.values) {
      pending.token.cancel();
    }
    _pending.clear();
    _initialNonce.fillRange(0, _initialNonce.length, 0);
    _key.dispose();
    reader.close();
  }
}

/// Owns a dedicated isolate: media bytes and crypt keys never pass through the
/// UI event loop. Only startup, URL renewal and shutdown cross this boundary.
class DirectPlaybackSession {
  DirectPlaybackSession._(
    this.uri,
    this._worker,
    this._commands,
    this._events,
    this._subscription,
    this._stopped,
  );
  final Uri uri;
  final Isolate _worker;
  final SendPort _commands;
  final ReceivePort _events;
  final StreamSubscription<dynamic> _subscription;
  final Completer<void> _stopped;
  Future<void>? _closing;

  static Future<DirectPlaybackSession> start({
    required DirectAccessManifest manifest,
    required DirectManifestRefresher refresh,
    String? cacheDirectory,
    int cacheLimit = 32 * 1024 * 1024,
  }) async {
    final sodiumFactory = (await SodiumInit.init()).isolateFactory;
    final events = ReceivePort();
    final ready = Completer<(SendPort, Uri)>();
    final stopped = Completer<void>();
    var closing = false;
    final subscription = events.listen((dynamic event) async {
      if (event == null || event is List && event.first == 'closed') {
        closing = true;
        if (!ready.isCompleted)
          ready.completeError(const DirectMediaException('播放工作线程已退出'));
        if (!stopped.isCompleted) stopped.complete();
      } else if (event is List && event.first == 'ready') {
        if (!ready.isCompleted)
          ready.complete((event[1] as SendPort, Uri.parse(event[2] as String)));
      } else if (event is List && event.first == 'refresh') {
        final reply = event[1] as SendPort;
        try {
          final next = await refresh();
          if (!closing) reply.send(next);
        } catch (_) {
          reply.send(const DirectMediaException('播放地址刷新失败，请重试'));
        }
      } else if (!ready.isCompleted) {
        ready.completeError(
          event is DirectMediaException
              ? event
              : const DirectMediaException('播放工作线程启动失败'),
        );
      }
    });
    Isolate? worker;
    try {
      worker = await Isolate.spawn(
        _directPlaybackWorker,
        (events.sendPort, manifest, sodiumFactory, cacheDirectory, cacheLimit),
        onError: events.sendPort,
        onExit: events.sendPort,
        debugName: 'imagefind-playback',
      );
      final (commands, uri) = await ready.future.timeout(
        const Duration(seconds: 30),
      );
      return DirectPlaybackSession._(
        uri,
        worker,
        commands,
        events,
        subscription,
        stopped,
      );
    } catch (_) {
      closing = true;
      worker?.kill(priority: Isolate.immediate);
      await subscription.cancel();
      events.close();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _request(String name) async {
    if (_closing != null) return {};
    final reply = ReceivePort();
    try {
      _commands.send([name, reply.sendPort]);
      return Map<String, dynamic>.from(
        await reply.first.timeout(const Duration(seconds: 2)) as Map,
      );
    } finally {
      reply.close();
    }
  }

  Future<void> beginSeek() async {
    await _request('seek');
  }

  Future<Map<String, dynamic>> diagnostics() => _request('stats');

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _commands.send('close');
    try {
      await _stopped.future.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      // Bound shutdown even if a remote provider no longer responds.
    } finally {
      _worker.kill(priority: Isolate.immediate);
      await _subscription.cancel();
      _events.close();
    }
  }
}

void _directPlaybackWorker(
  (SendPort, DirectAccessManifest, SodiumFactory, String?, int) args,
) async {
  final (events, manifest, sodiumFactory, cacheDirectory, cacheLimit) = args;
  final commands = ReceivePort();
  _LocalPlaybackSession? session;
  try {
    final sodium = await sodiumFactory();
    session = await _LocalPlaybackSession.start(
      manifest: manifest,
      sodium: sodium,
      cacheDirectory: cacheDirectory,
      cacheLimit: cacheLimit,
      refresh: () async {
        final reply = ReceivePort();
        try {
          events.send(['refresh', reply.sendPort]);
          final result = await reply.first.timeout(const Duration(seconds: 30));
          if (result is DirectAccessManifest) return result;
          throw const DirectMediaException('播放地址刷新失败，请重试');
        } finally {
          reply.close();
        }
      },
    );
    events.send(['ready', commands.sendPort, session.uri.toString()]);
    await for (final command in commands) {
      if (command == 'close') break;
      if (command is List && command.length == 2 && command[1] is SendPort) {
        if (command[0] == 'seek') session.beginSeek();
        (command[1] as SendPort).send(session.diagnostics);
      }
    }
  } catch (error) {
    events.send(
      error is DirectMediaException
          ? error
          : const DirectMediaException('加密播放工作线程失败'),
    );
  } finally {
    await session?.close();
    commands.close();
    events.send(['closed']);
  }
}

class _LocalPlaybackSession {
  _LocalPlaybackSession._(this._server, this._decryptor, this.uri);

  final HttpServer _server;
  final RcloneRangeDecryptor _decryptor;
  int generation = 0, cancelledRequests = 0, discardedBytes = 0;
  final _active = <PlaybackReadCancellation, HttpResponse>{};
  Map<String, dynamic> get diagnostics => {
    'generation': generation,
    'active_reads': _decryptor.gate.active,
    'peak_reads': _decryptor.gate.peak,
    'upstream_reads': _decryptor.upstreamReads,
    'cache_hits': _decryptor.cacheHits,
    'merged_reads': _decryptor.mergedReads,
    'cancelled_requests': cancelledRequests,
    'discarded_bytes': discardedBytes,
  };
  void beginSeek() {
    generation++;
    for (final entry in _active.entries.toList()) {
      cancelledRequests++;
      entry.key.cancel();
      unawaited(entry.value.close().catchError((Object _) {}));
    }
    if (const bool.fromEnvironment('IMAGEFIND_PLAYBACK_DIAGNOSTICS'))
      debugPrint('playback_seek $diagnostics');
  }

  final Uri uri;
  bool _closed = false;

  static Future<_LocalPlaybackSession> start({
    required DirectAccessManifest manifest,
    required DirectManifestRefresher refresh,
    required Sodium sodium,
    String? cacheDirectory,
    int cacheLimit = 32 * 1024 * 1024,
  }) async {
    final reader = DirectCloudReader(
      manifest,
      refresh,
      playback: true,
      cache: cacheDirectory == null
          ? null
          : PlaybackRangeCache(
              Directory(cacheDirectory),
              manifest.ciphertextSize,
              limitBytes: cacheLimit,
            ),
    );
    final decryptor = await RcloneRangeDecryptor.create(
      reader,
      sodiumInstance: sodium,
    );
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
    late final _LocalPlaybackSession session;
    session = _LocalPlaybackSession._(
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
    final cancel = PlaybackReadCancellation();
    final epoch = generation;
    _active[cancel] = response;
    try {
      const window = 512 * 1024;
      var cursor = start;
      var disconnected = false;
      unawaited(
        response.done.then<void>(
          (_) {
            disconnected = true;
            cancel.cancel();
          },
          onError: (Object _) {
            disconnected = true;
            cancel.cancel();
          },
        ),
      );
      while (!_closed &&
          !disconnected &&
          !cancel.cancelled &&
          epoch == generation &&
          cursor <= end) {
        final windowEnd = min(end, cursor + window - 1);
        final bytes = await _decryptor.read(cursor, windowEnd, cancel: cancel);
        if (cancel.cancelled || epoch != generation) {
          discardedBytes += bytes.length;
          break;
        }
        response.add(bytes);
        await response.flush();
        cursor = windowEnd + 1;
      }
    } catch (_) {
      await response.close();
      return;
    } finally {
      cancel.cancel();
      _active.remove(cancel);
    }
    await response.close();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    beginSeek();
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
}) async {
  final reader = DirectCloudReader(manifest, refresh);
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
