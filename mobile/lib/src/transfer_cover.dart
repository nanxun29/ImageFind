import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'api.dart';

/// Small, durable thumbnails. Native extraction runs on one background thread;
/// unchanged rows reuse their future and never decode video during rebuilds.
class TransferCover extends StatefulWidget {
  const TransferCover({
    super.key,
    required this.api,
    this.url,
    this.videoId,
    this.localPath,
  });
  final ImageFindApi api;
  final String? url, videoId, localPath;
  @override
  State<TransferCover> createState() => _TransferCoverState();
}

class _TransferCoverState extends State<TransferCover> {
  static const _channel = MethodChannel('imagefind/thumbnails');
  static final _pending = <String, Future<File?>>{};
  late Future<File?> _image;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TransferCover old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url ||
        old.localPath != widget.localPath ||
        old.videoId != widget.videoId ||
        old.api != widget.api)
      _load();
  }

  void _load() {
    final id = sha256
        .convert(
          utf8.encode(
            '${widget.api.serverRoot}|${widget.videoId}|${widget.url}|${widget.localPath}',
          ),
        )
        .toString();
    if (_pending.length > 160) _pending.remove(_pending.keys.first);
    _image = _pending.putIfAbsent(id, () => _resolve(id));
  }

  Future<File?> _resolve(String id) async {
    try {
      final root = await getTemporaryDirectory();
      final cache = Directory('${root.path}/transfer_covers');
      final target = File('${cache.path}/$id.jpg');
      if (await target.exists()) return target;
      Uint8List? bytes;
      final local = widget.localPath;
      if (local != null &&
          local.isNotEmpty &&
          (Platform.isAndroid || Platform.isIOS)) {
        try {
          bytes = await _channel.invokeMethod<Uint8List>('extract', {
            'path': local,
          });
        } catch (_) {}
      }
      if (bytes == null) {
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
            if (file != null)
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
