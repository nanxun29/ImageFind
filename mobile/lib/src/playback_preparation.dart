import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'api.dart';
import 'direct_media.dart';
import 'models.dart';
import 'playback_cache.dart';

class PreparedPlayback {
  PreparedPlayback(
    this.id,
    this.server,
    this.proxy,
    this.manifest,
    this.directory,
    this.limit,
  );
  final String id, server;
  final bool proxy;
  final DirectAccessManifest manifest;
  final Directory directory;
  final int limit;
  PlaybackRangeCache get cache =>
      PlaybackRangeCache(directory, manifest.ciphertextSize, limitBytes: limit);
}

class PlaybackPreparation {
  int _generation = 0;
  static const _native = MethodChannel('imagefind/playback_preload');
  String? _nativeId;
  CancelToken? _cancel;
  DirectCloudReader? _reader;
  PreparedPlayback? next;
  PreparedPlayback? active;
  bool _closed = false;
  static Future<Directory> root() async =>
      Directory('${(await getTemporaryDirectory()).path}/playback-ranges');
  static Future<void> clear() async {
    final directory = await root();
    await PlaybackRangeCache.prune(directory, 0);
  }

  void cancel() {
    _generation++;
    final id = _nativeId;
    _nativeId = null;
    if (id != null)
      unawaited(
        _native
            .invokeMethod<void>('cancel', {'id': id})
            .catchError((Object _) {}),
      );
    _cancel?.cancel();
    _reader?.close();
    _reader = null;
  }

  void close() {
    _closed = true;
    cancel();
    next = active = null;
  }

  PreparedPlayback? take(String id, String server, bool proxy) {
    final candidate = next;
    if (candidate?.id != id ||
        candidate?.server != server ||
        candidate?.proxy != proxy) {
      active = null;
      return null;
    }
    cancel();
    next = null;
    return active = candidate;
  }

  static Future<DirectAccessManifest> manifest(
    ImageFindApi api,
    VideoRecord video,
    bool proxy,
  ) async {
    if (!proxy) return api.createDirectAccess(video.id, purpose: 'playback');
    final url = api.streamUri(video, proxy: true).toString();
    final headers = api.mediaHeaders;
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
        headers: {...headers, 'Accept-Encoding': 'identity'},
        validateStatus: (_) => true,
      ),
    );
    try {
      final head = await client.head<void>(url);
      var size = head.statusCode == 200
          ? int.tryParse(head.headers.value('content-length') ?? '')
          : null;
      var contentType =
          head.headers.value('content-type') ?? 'application/octet-stream';
      if (size == null || size <= 0) {
        final probe = await client.get<ResponseBody>(
          url,
          options: Options(
            responseType: ResponseType.stream,
            headers: {'Range': 'bytes=0-0'},
          ),
        );
        final range = probe.headers.value('content-range');
        size = probe.statusCode == 206
            ? int.tryParse(
                RegExp(r'/(\d+)$').firstMatch(range ?? '')?.group(1) ?? '',
              )
            : null;
        contentType = probe.headers.value('content-type') ?? contentType;
        await probe.data?.stream.listen((_) {}).cancel();
      }
      if (size == null || size <= 0)
        throw const DirectMediaException('服务器尚未提供可验证的文件长度');
      return DirectAccessManifest(
        encoding: 'identity',
        url: url,
        headers: headers,
        fileName: video.title,
        contentType: contentType,
        plaintextSize: size,
        ciphertextSize: size,
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> prepare(
    ImageFindApi api,
    VideoRecord video,
    bool proxy,
    Map<String, dynamic> settings,
    bool Function() allowed,
  ) async {
    if (_closed || settings['network'] == 'off') return;
    cancel();
    final generation = _generation;
    final token = _cancel = CancelToken();
    try {
      if (!proxy &&
          video.sourceMode == 'encrypted' &&
          Uri.parse(api.serverRoot!).scheme == 'http' &&
          (await SharedPreferences.getInstance()).getBool(
                'insecure_encrypted_direct_ack',
              ) !=
              true)
        return;
      final networks = await Connectivity().checkConnectivity();
      if (networks.contains(ConnectivityResult.none) ||
          settings['network'] == 'wifi' &&
              !networks.any(
                (v) =>
                    v == ConnectivityResult.wifi ||
                    v == ConnectivityResult.ethernet,
              ))
        return;
      if (!allowed()) return;
      final server = api.serverRoot!;
      final source =
          next?.id == video.id && next?.server == server && next?.proxy == proxy
          ? next!.manifest
          : await manifest(api, video, proxy);
      if (generation != _generation || _closed || !allowed()) return;
      final directory =
          next?.id == video.id && next?.server == server && next?.proxy == proxy
          ? next!.directory
          : Directory(
              '${(await root()).path}/${DateTime.now().microsecondsSinceEpoch}',
            );
      await directory.create(recursive: true);
      final budget = (settings['cacheMiB'] as num).toInt() * 1024 * 1024;
      var activeBytes = 0;
      final playing = active?.directory;
      if (playing != null && await playing.exists()) {
        await for (final file in playing.list()) {
          if (file is File) activeBytes += await file.length();
        }
      }
      final available = max(0, budget - activeBytes - 2 * 1024 * 1024);
      final full =
          settings['preload'] == 'full' && source.ciphertextSize <= available;
      final estimated = video.durationMs > 0
          ? (source.ciphertextSize * 30000 / video.durationMs).ceil()
          : 8 * 1024 * 1024;
      final limit = min(
        source.ciphertextSize,
        full ? available : min(32 * 1024 * 1024, max(1024 * 1024, estimated)),
      );
      next = PreparedPlayback(
        video.id,
        server,
        proxy,
        source,
        directory,
        full ? source.ciphertextSize : limit,
      );
      await PlaybackRangeCache.prune(
        await root(),
        max(0, budget - limit),
        keep: {directory.path, if (playing != null) playing.path},
      );
      if (settings['preload'] == 'address' || available < 2 * 1024 * 1024)
        return;
      if (Platform.isAndroid && settings['background'] == true) {
        final id = _nativeId = '${identityHashCode(this)}-$generation';
        await _native.invokeMethod<void>('start', {
          'id': id,
          'directory': directory.path,
          'url': source.url,
          'headers': source.headers,
          'hash': source.sha256,
          'size': source.ciphertextSize,
          'limit': limit,
          'wifi': settings['network'] == 'wifi',
        });
        return;
      }
      final reader = _reader = DirectCloudReader(
        source,
        () => manifest(api, video, proxy),
        cache: next!.cache,
        playback: true,
      );
      // Tail metadata is required by non-faststart MP4, and counts in the budget.
      final tail = min(source.ciphertextSize, PlaybackRangeCache.blockSize);
      var consumed = 0;
      for (
        var offset = 0;
        offset < min(source.ciphertextSize, limit - tail);
        offset += PlaybackRangeCache.blockSize
      ) {
        if (generation != _generation || _closed || !allowed()) return;
        final currentNetwork = await Connectivity().checkConnectivity();
        if (currentNetwork.contains(ConnectivityResult.none) ||
            settings['network'] == 'wifi' &&
                !currentNetwork.any(
                  (v) =>
                      v == ConnectivityResult.wifi ||
                      v == ConnectivityResult.ethernet,
                ))
          return;
        final end = min(
          source.ciphertextSize - 1,
          offset + PlaybackRangeCache.blockSize - 1,
        );
        await reader.read(offset, end, cancel: token);
        consumed += end - offset + 1;
        // Yield to active playback, UI and formal transfer queues.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (generation == _generation && allowed() && consumed + tail <= limit) {
        await reader.read(
          source.ciphertextSize - tail,
          source.ciphertextSize - 1,
          cancel: token,
        );
      }
    } catch (_) {
      /* Preparation is speculative and never interrupts playback. */
    } finally {
      if (generation == _generation) {
        _reader?.close();
        _reader = null;
      }
    }
  }
}
