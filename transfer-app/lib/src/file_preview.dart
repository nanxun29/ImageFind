import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'file_provider.dart';
import 'system_api.dart';

const previewBudget = 16 * 1024 * 1024;
const previewChunk = 2 * 1024 * 1024;

/// Only random-access reads are permitted. Never stage a remote movie in full.
Future<Uint8List> previewRange(
  FileProvider provider,
  String path,
  int offset,
  int length,
) async {
  if (offset < 0 || length < 1 || length > previewChunk)
    throw ArgumentError('range');
  if (provider is WebDavProvider) {
    final response = await provider.request(
      'GET',
      path,
      headers: {'Range': 'bytes=$offset-${offset + length - 1}'},
      responseType: ResponseType.stream,
    );
    final body = response.data as ResponseBody;
    if (response.statusCode != 206 ||
        response.headers.value('content-range')?.startsWith('bytes $offset-') !=
            true) {
      await body.stream.listen((_) {}).cancel();
      throw StateError('Range unsupported');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in body.stream) {
      if (bytes.length + chunk.length > length)
        throw StateError('Invalid range response');
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
  if (provider is SftpProvider) {
    final file = await provider.sftp.open(cleanRemotePath(path));
    try {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.read(offset: offset, length: length)) {
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } finally {
      await file.close();
    }
  }
  if (provider is SmbProvider) {
    final file = File(
      '${(await getTemporaryDirectory()).path}/preview_range_${taskId()}',
    );
    try {
      await provider.operation(
        'range',
        path,
        destination: '$offset,$length',
        local: file.path,
      );
      return await file.readAsBytes();
    } finally {
      if (await file.exists()) await file.delete();
    }
  }
  throw UnsupportedError('No bounded range reader');
}

/// Token-scoped loopback bridge for Android's decoder, with a total byte cap.
class PreviewRangeServer {
  PreviewRangeServer(this.size, this.read);
  final int size;
  final Future<Uint8List> Function(int, int) read;
  final token = taskId();
  HttpServer? _server;
  int consumed = 0;
  bool closed = false;
  Future<String> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) async {
      try {
        if (closed || request.uri.path != '/$token') {
          request.response.statusCode = 404;
          return;
        }
        request.response.headers.set('Accept-Ranges', 'bytes');
        request.response.headers.contentType = ContentType('video', 'mp4');
        if (request.method == 'HEAD') {
          request.response.contentLength = size;
          return;
        }
        if (request.method != 'GET') {
          request.response.statusCode = 405;
          return;
        }
        final match = RegExp(
          r'^bytes=(\d+)-(\d*)$',
        ).firstMatch(request.headers.value('range') ?? '');
        final start = match == null ? 0 : int.parse(match[1]!);
        final end = min(
          size - 1,
          min(
            start + previewChunk - 1,
            match == null || match[2]!.isEmpty
                ? size - 1
                : int.parse(match[2]!),
          ),
        );
        final length = end - start + 1;
        if (start < 0 || length < 1 || consumed + length > previewBudget) {
          request.response.statusCode = 416;
          return;
        }
        consumed += length;
        final bytes = await read(start, length);
        if (closed) {
          request.response.statusCode = 503;
          return;
        }
        request.response.statusCode = 206;
        request.response.headers.set(
          'Content-Range',
          'bytes $start-${start + bytes.length - 1}/$size',
        );
        request.response.contentLength = bytes.length;
        request.response.add(bytes);
      } catch (_) {
        try {
          request.response.statusCode = 503;
        } catch (_) {}
      } finally {
        try {
          await request.response.close();
        } catch (_) {}
      }
    });
    return 'http://127.0.0.1:${_server!.port}/$token';
  }

  Future<void> close() async {
    closed = true;
    await _server?.close(force: true);
  }
}

class FilePreview extends StatefulWidget {
  const FilePreview({
    super.key,
    required this.api,
    required this.location,
    required this.row,
    required this.fallback,
  });
  final TransferApi api;
  final Map<String, dynamic> location, row;
  final IconData fallback;
  static Future<void> clearCache() async {
    final directory = Directory(
      '${(await getTemporaryDirectory()).path}/file_thumbnails',
    );
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  @override
  State<FilePreview> createState() => _FilePreviewState();
}

class _FilePreviewState extends State<FilePreview> with WidgetsBindingObserver {
  static const channel = MethodChannel('imagefind/file_thumbnails');
  static final _waiting = <Completer<void>>[];
  static int _active = 0;
  static Future<void> _acquire() async {
    if (_active >= 2) {
      final waiter = Completer<void>();
      _waiting.add(waiter);
      await waiter.future;
    }
    _active++;
  }

  static void _release() {
    _active--;
    if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
  }

  File? image;
  bool cancelled = false;
  bool expired = false;
  bool loading = false, retryOnResume = false;
  FileProvider? provider;
  PreviewRangeServer? server;
  Dio? http;
  Timer? deadline;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      expired = true;
      provider?.close();
      http?.close(force: true);
      unawaited(server?.close() ?? Future.value());
    } else if (image == null && !cancelled) {
      expired = false;
      if (loading) {
        retryOnResume = true;
      } else {
        unawaited(load());
      }
    }
  }

  @override
  void dispose() {
    cancelled = true;
    WidgetsBinding.instance.removeObserver(this);
    deadline?.cancel();
    provider?.close();
    http?.close(force: true);
    unawaited(server?.close() ?? Future.value());
    super.dispose();
  }

  Future<void> load() async {
    loading = true;
    await _acquire();
    try {
      if (cancelled || expired) return;
      final row = widget.row, location = widget.location;
      if (!{'image', 'video'}.contains(row['kind'])) return;
      final directory = Directory(
        '${(await getTemporaryDirectory()).path}/file_thumbnails',
      );
      await directory.create(recursive: true);
      final key = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                widget.api.root,
                widget.api.session['user_id'] ??
                    widget.api.session['session_token'],
                location,
                row['uri'] ?? row['path'] ?? row['id'],
                row['size'],
                row['modified'],
                row['validator'],
              ]),
            ),
          )
          .toString();
      final cached = File('${directory.path}/$key.jpg');
      if (await cached.exists()) {
        await cached.setLastModified(DateTime.now());
        if (mounted) setState(() => image = cached);
        return;
      }
      final local =
          location['local'] == true &&
          location['connection_id'] == null &&
          location['archive_id'] == null;
      if (!local &&
          await const MethodChannel(
                'imagefind/transfers',
              ).invokeMethod<bool>('previewAllowed') !=
              true)
        return;
      deadline = Timer(const Duration(seconds: 10), () {
        expired = true;
        provider?.close();
        http?.close(force: true);
        unawaited(server?.close() ?? Future.value());
      });
      Uint8List? bytes;
      String? path;
      File? temporary;
      try {
        if (local) {
          path = '${row['uri'] ?? row['path'] ?? ''}';
        } else if (location['connection_id'] != null) {
          provider = await FileProvider.connect(
            '${location['connection_id']}',
            identity: location['connection_identity'] as String?,
          );
          if (cancelled || expired) {
            provider!.close();
            return;
          }
          final size = (row['size'] as num?)?.toInt() ?? 0;
          if (size <= 0) return;
          if (row['kind'] == 'image') {
            if (size > previewBudget) return;
            final data = BytesBuilder(copy: false);
            for (var at = 0; at < size; at += previewChunk) {
              if (cancelled) return;
              data.add(
                await previewRange(
                  provider!,
                  '${row['path']}',
                  at,
                  min(previewChunk, size - at),
                ),
              );
            }
            temporary = File('${directory.path}/$key.tmp');
            await temporary.writeAsBytes(data.takeBytes());
            path = temporary.path;
          } else {
            server = PreviewRangeServer(
              size,
              (offset, length) =>
                  previewRange(provider!, '${row['path']}', offset, length),
            );
            path = await server!.start();
          }
        } else if ('${row['thumbnail_url'] ?? ''}'.isNotEmpty) {
          final root = Uri.parse(widget.api.root),
              url = root.resolve('${row['thumbnail_url']}');
          if (url.origin != root.origin) return;
          http = Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 8),
              followRedirects: false,
            ),
          );
          final response = await http!.get<ResponseBody>(
            url.toString(),
            options: Options(
              responseType: ResponseType.stream,
              headers: widget.api.headers,
            ),
          );
          final data = BytesBuilder(copy: false);
          await for (final chunk in response.data!.stream) {
            if (data.length + chunk.length > previewBudget)
              throw StateError('preview too large');
            data.add(chunk);
          }
          temporary = File('${directory.path}/$key.tmp');
          await temporary.writeAsBytes(data.takeBytes());
          path = temporary.path;
        }
        if (path == null || cancelled || expired) return;
        bytes = await channel
            .invokeMethod<Uint8List>('extract', {
              'path': path,
              'image': row['kind'] == 'image' || temporary != null,
            })
            .timeout(const Duration(seconds: 10));
      } finally {
        await server?.close();
        provider?.close();
        http?.close(force: true);
        if (temporary != null && await temporary.exists())
          await temporary.delete();
      }
      if (cancelled || expired || bytes == null) return;
      await cached.writeAsBytes(bytes, flush: true);
      final files = await directory
          .list()
          .where((entry) => entry.path.endsWith('.jpg'))
          .cast<File>()
          .toList();
      final stats = await Future.wait(
        files.map((f) async => (file: f, stat: await f.stat())),
      );
      stats.sort((a, b) => a.stat.modified.compareTo(b.stat.modified));
      var total = stats.fold<int>(0, (n, e) => n + e.stat.size);
      for (final entry in stats) {
        if (total <= 64 * 1024 * 1024) break;
        try {
          await entry.file.delete();
          total -= entry.stat.size;
        } catch (_) {}
      }
      if (mounted) setState(() => image = cached);
    } catch (_) {
      /* Keep the normal file icon for unavailable previews. */
    } finally {
      deadline?.cancel();
      _release();
      loading = false;
      if (retryOnResume &&
          mounted &&
          !cancelled &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        retryOnResume = false;
        expired = false;
        unawaited(load());
      }
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 48,
    height: 36,
    child: image == null
        ? Icon(widget.fallback, size: 24)
        : ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Image.file(
              image!,
              fit: BoxFit.cover,
              cacheWidth: 160,
              errorBuilder: (_, _, _) => Icon(widget.fallback, size: 24),
            ),
          ),
  );
}
