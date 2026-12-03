import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'api.dart';
import 'upload_cover_cache.dart';

/// Small, durable thumbnails. Native extraction runs on one background thread;
/// unchanged rows reuse their future and never decode video during rebuilds.
class TransferCover extends StatefulWidget {
  const TransferCover({
    super.key,
    required this.api,
    this.url,
    this.videoId,
    this.localPath,
    this.uploadId,
    this.taskKey,
    this.masked = false,
    this.offlineOnly = false,
    this.resolveLocalPath,
  });
  final ImageFindApi api;
  final bool masked, offlineOnly;
  final String? url, videoId, localPath, uploadId, taskKey;
  final Future<String?> Function()? resolveLocalPath;
  @override
  State<TransferCover> createState() => _TransferCoverState();
}

class _TransferCoverState extends State<TransferCover> {
  static const _channel = MethodChannel('imagefind/thumbnails');
  static final _pending = <String, Future<File?>>{};
  late Future<File?> _image;
  Timer? _retry;
  int _attempts = 0;
  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TransferCover old) {
    super.didUpdateWidget(old);
    if (old.masked != widget.masked ||
        old.offlineOnly != widget.offlineOnly ||
        old.url != widget.url ||
        old.localPath != widget.localPath ||
        old.videoId != widget.videoId ||
        old.api != widget.api ||
        old.uploadId != widget.uploadId ||
        old.taskKey != widget.taskKey)
      _load();
  }

  void _load() {
    _retry?.cancel();
    if (widget.masked) {
      _image = Future.value(null);
      return;
    }
    final id = sha256
        .convert(
          utf8.encode(
            '${widget.offlineOnly}|${widget.api.serverRoot}|${widget.videoId}|${widget.url}|${widget.localPath}|${widget.uploadId}|${widget.taskKey}',
          ),
        )
        .toString();
    if (_pending.length > 160) _pending.remove(_pending.keys.first);
    _retry?.cancel();
    final future = _pending.putIfAbsent(id, () => _resolve(id));
    _image = future;
    unawaited(
      future.then((file) {
        if (file == null) {
          if (identical(_pending[id], future)) _pending.remove(id);
          if (mounted && identical(_image, future) && _attempts++ < 3) {
            _retry = Timer(const Duration(seconds: 10), () {
              if (mounted) setState(_load);
            });
          }
        }
      }),
    );
  }

  Future<File?> _resolve(String id) async {
    try {
      final saved = await UploadCoverCache.find(
        widget.api.serverRoot ?? '',
        uploadId: widget.uploadId,
        taskKey: widget.taskKey,
      );
      if (saved != null) return saved;
      final root = await getTemporaryDirectory();
      final cache = Directory('${root.path}/transfer_covers');
      final target = File('${cache.path}/$id.jpg');
      if (await target.exists()) return target;
      Uint8List? bytes;
      final local = widget.localPath ?? await widget.resolveLocalPath?.call();
      if (local != null &&
          local.isNotEmpty &&
          (Platform.isAndroid || Platform.isIOS)) {
        try {
          bytes = await _channel.invokeMethod<Uint8List>('extract', {
            'path': Uri.tryParse(local)?.scheme == 'file'
                ? Uri.parse(local).toFilePath()
                : local,
          });
        } catch (_) {}
      }
      if (bytes == null && !widget.offlineOnly) {
        var url = widget.url;
        if ((url == null || url.isEmpty) &&
            widget.videoId?.isNotEmpty == true) {
          url = (await widget.api.video(widget.videoId!)).thumbnailUrl;
        }
        if (url?.isNotEmpty == true) {
          final dio = Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 15),
            ),
          );
          try {
            final response = await dio.get<List<int>>(
              widget.api.thumbnailUri(url).toString(),
              options: Options(
                responseType: ResponseType.bytes,
                headers: widget.api.mediaHeaders,
              ),
            );
            if (response.data != null)
              bytes = Uint8List.fromList(response.data!);
          } finally {
            dio.close();
          }
        }
      }
      if (bytes == null || bytes.isEmpty) return null;
      await cache.create(recursive: true);
      await target.writeAsBytes(bytes);
      return target;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: SizedBox(
      width: 88,
      height: 58,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: FutureBuilder<File?>(
          future: _image,
          builder: (context, snapshot) {
            final file = snapshot.data;
            if (!widget.masked && file != null)
              return Image.file(
                file,
                fit: BoxFit.cover,
                cacheWidth: 240,
                errorBuilder: (_, _, _) => const Icon(Icons.movie_outlined),
              );
            return const Center(
              child: Icon(Icons.movie_outlined, semanticLabel: '暂无视频封面'),
            );
          },
        ),
      ),
    ),
  );
}
