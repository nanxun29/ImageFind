import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models.dart';
import '../state.dart';
import '../offline_actions.dart';
import '../widgets.dart';
import 'player_screen.dart';

/// Resolve the media type before constructing a playback engine.
class MediaScreen extends ConsumerStatefulWidget {
  const MediaScreen({
    super.key,
    required this.videoId,
    this.initialVideo,
    this.queue = const [],
    this.localSources = const {},
    this.queueOrigin = 'single',
    this.startMs,
    this.collectionId,
    this.collectionLevel = false,
    this.collectionParentId,
    this.collectionSort = 'default',
    this.collectionDescending = false,
  });
  final String videoId;
  final VideoRecord? initialVideo;
  final List<VideoRecord> queue;
  final Map<String, String> localSources;
  final String queueOrigin;
  final int? startMs;
  final String? collectionId;
  final bool collectionLevel, collectionDescending;
  final String? collectionParentId;
  final String collectionSort;
  @override
  ConsumerState<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends ConsumerState<MediaScreen> {
  late Future<VideoRecord> _record;
  @override
  void initState() {
    super.initState();
    _record = _resolve();
  }

  Future<VideoRecord> _resolve() async {
    final api = ref.read(apiProvider);
    if (widget.localSources.containsKey(widget.videoId) &&
        widget.initialVideo != null)
      return widget.initialVideo!;
    if (widget.initialVideo?.isImage == true) return widget.initialVideo!;
    if (api.isConfigured) {
      try {
        final row = await ref
            .read(offlineDatabaseProvider)
            .downloadFor(widget.videoId);
        if (row?.status == 'completed') {
          return widget.initialVideo ??
              VideoRecord(id: widget.videoId, title: row!.title, durationMs: 0);
        }
      } catch (_) {
        // An unavailable local database must not block ordinary online media.
        // Explicit offline routes keep their own local-only error handling.
      }
    }
    return widget.initialVideo ?? await api.video(widget.videoId);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<VideoRecord>(
    future: _record,
    builder: (context, snapshot) {
      if (snapshot.hasError)
        return Scaffold(
          appBar: AppBar(),
          body: Center(
            child: TextButton(
              onPressed: () => setState(() {
                _record = ref
                    .read(apiProvider)
                    .video(widget.videoId, force: true);
              }),
              child: const Text('加载失败，重试'),
            ),
          ),
        );
      final record = snapshot.data;
      if (record == null)
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: CircularProgressIndicator()),
        );
      if (!record.isImage)
        return PlayerScreen(
          videoId: widget.videoId,
          initialVideo: record,
          localSources: widget.localSources,
          queueOrigin: widget.queueOrigin,
          queue: widget.queue.where((item) => !item.isImage).toList(),
          startMs: widget.startMs,
          collectionId: widget.collectionId,
          collectionLevel: widget.collectionLevel,
          collectionParentId: widget.collectionParentId,
          collectionSort: widget.collectionSort,
          collectionDescending: widget.collectionDescending,
        );
      return ImageMediaScreen(initial: record, queue: widget.queue);
    },
  );
}

class ImageMediaScreen extends ConsumerStatefulWidget {
  const ImageMediaScreen({
    super.key,
    required this.initial,
    this.queue = const [],
  });
  final VideoRecord initial;
  final List<VideoRecord> queue;
  @override
  ConsumerState<ImageMediaScreen> createState() => _ImageMediaScreenState();
}

class _ImageMediaScreenState extends ConsumerState<ImageMediaScreen> {
  late VideoRecord _image = widget.initial;
  final _transform = TransformationController();
  bool _busy = false;
  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _step(int delta) {
    final images = widget.queue.where((item) => item.isImage).toList();
    final next = images.indexWhere((item) => item.id == _image.id) + delta;
    if (next < 0 || next >= images.length) return;
    setState(() {
      _image = images[next];
      _transform.value = Matrix4.identity();
    });
  }

  Future<void> _favorite() async {
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).updateVideoState(_image.id, {
        'favorited': !_image.favorited,
      });
      if (mounted)
        setState(() => _image = _image.copyWith(favorited: !_image.favorited));
    } catch (error) {
      if (mounted) showMessage(context, '收藏失败：$error', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    final images = widget.queue.where((item) => item.isImage).toList();
    final index = images.indexWhere((item) => item.id == _image.id);
    return Theme(
      data: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          leading: BackButton(
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          title: Text(_image.title),
          actions: [
            IconButton(
              tooltip: '图片信息',
              icon: const Icon(Icons.info_outline),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('图片信息'),
                  content: Text(
                    '${_image.title}\n${_image.width} × ${_image.height}\n${_image.imageFormat.isEmpty ? _image.mimeType : _image.imageFormat}\n${_image.sizeBytes} 字节\n${_image.sourceName}',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: _image.favorited ? '取消收藏' : '收藏',
              onPressed: _busy ? null : _favorite,
              icon: Icon(
                _image.favorited ? Icons.favorite : Icons.favorite_border,
              ),
            ),
            IconButton(
              tooltip: '下载图片',
              icon: const Icon(Icons.download_outlined),
              onPressed: () =>
                  downloadOfflineWithFallback(context, ref, _image),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: InteractiveViewer(
                  transformationController: _transform,
                  minScale: 0.5,
                  maxScale: 8,
                  child: Center(
                    child: Image.network(
                      api
                          .absoluteUri(
                            _image.previewUrl ??
                                '/api/v1/media/${_image.id}/preview',
                          )
                          .toString(),
                      headers: api.mediaHeaders,
                      fit: BoxFit.contain,
                      loadingBuilder: (_, child, progress) => progress == null
                          ? child
                          : const CircularProgressIndicator(),
                      errorBuilder: (_, _, _) =>
                          const Text('图片加载失败，请检查网络后重新打开'),
                    ),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: '上一张',
                    onPressed: index > 0 ? () => _step(-1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text(index >= 0 ? '${index + 1} / ${images.length}' : '图片'),
                  IconButton(
                    tooltip: '下一张',
                    onPressed: index >= 0 && index + 1 < images.length
                        ? () => _step(1)
                        : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
