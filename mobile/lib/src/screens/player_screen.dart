import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../api.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../transfer_services.dart';
import '../widgets.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.videoId,
    this.initialVideo,
    this.startMs = 0,
  });
  final String videoId;
  final VideoRecord? initialVideo;
  final int startMs;
  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  late final Player _player;
  late final VideoController _controller;
  StreamSubscription<String>? _errorSubscription;
  Timer? _progressTimer;
  VideoRecord? _video;
  bool _loading = true;
  bool _fallbackAttempted = false;
  bool _favorited = false;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player = Player();
    _controller = VideoController(_player);
    _video = widget.initialVideo;
    _favorited = _video?.favorited ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  Future<void> _initialize() async {
    final api = ref.read(apiProvider);
    if (_video == null) {
      try {
        final videos = await api.videos();
        _video = videos.where((item) => item.id == widget.videoId).firstOrNull;
      } catch (_) {}
    }
    _video ??= VideoRecord(id: widget.videoId, title: '视频详情', durationMs: 0);
    _errorSubscription = _player.stream.error.listen((message) {
      if (message.isNotEmpty && !_fallbackAttempted) _openHlsFallback();
    });
    final offline = await ref
        .read(offlineDatabaseProvider)
        .downloadFor(widget.videoId);
    final useOffline =
        offline?.status == 'completed' &&
        offline != null &&
        await File(offline.localPath).exists();
    await _player.open(
      useOffline
          ? Media(offline.localPath)
          : Media(
              api.streamUri(_video!).toString(),
              httpHeaders: api.mediaHeaders,
            ),
      play: true,
    );
    if (widget.startMs > 0)
      await _player.seek(Duration(milliseconds: widget.startMs));
    _progressTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _saveProgress(),
    );
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openHlsFallback() async {
    _fallbackAttempted = true;
    final api = ref.read(apiProvider);
    try {
      final result = await api.postMap(
        'videos/${widget.videoId}/preview',
        data: {'start_ms': _player.state.position.inMilliseconds},
      );
      final playlist = api.absoluteUri(result['playlist_url']?.toString());
      if (playlist.hasScheme)
        await _player.open(
          Media(playlist.toString(), httpHeaders: api.mediaHeaders),
          play: true,
        );
    } on ApiException catch (error) {
      if (mounted)
        showMessage(context, '播放器无法打开此视频：${error.message}', error: true);
    }
  }

  Future<void> _saveProgress({bool completed = false}) async {
    if (_video == null) return;
    try {
      await ref.read(apiProvider).updateVideoState(widget.videoId, {
        'progress_ms': _player.state.position.inMilliseconds,
        if (completed) 'completed': true,
      });
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached)
      _saveProgress();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _errorSubscription?.cancel();
    _saveProgress();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video =
        _video ??
        widget.initialVideo ??
        VideoRecord(id: widget.videoId, title: '视频详情', durationMs: 0);
    final player = _PlayerPane(
      player: _player,
      controller: _controller,
      loading: _loading,
      onBack: () => Navigator.of(context).maybePop(),
    );
    final detail = _DetailPane(
      video: video,
      player: _player,
      tab: _tab,
      favorited: _favorited,
      onTab: (value) => setState(() => _tab = value),
      onFavorite: _toggleFavorite,
      onMarker: _addMarker,
      onOffline: _downloadOffline,
    );
    return Scaffold(
      backgroundColor: context.isDark
          ? AppColors.darkCanvas
          : AppColors.lightCanvas,
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 840) {
            return SafeArea(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 6,
                    child: ColoredBox(
                      color: Colors.black,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: player,
                      ),
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    color: Theme.of(context).dividerColor,
                  ),
                  Expanded(flex: 5, child: detail),
                ],
              ),
            );
          }
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: player),
              SliverToBoxAdapter(child: detail),
            ],
          );
        },
      ),
    );
  }

  Future<void> _toggleFavorite() async {
    final next = !_favorited;
    setState(() => _favorited = next);
    try {
      await ref.read(apiProvider).updateVideoState(widget.videoId, {
        'favorited': next,
      });
    } on ApiException catch (error) {
      if (mounted) {
        setState(() => _favorited = !next);
        showMessage(context, error.message, error: true);
      }
    }
  }

  Future<void> _addMarker() async {
    try {
      await ref
          .read(apiProvider)
          .addMarker(widget.videoId, _player.state.position.inMilliseconds);
      if (mounted) {
        showMessage(
          context,
          '已记住 ${formatDuration(_player.state.position.inMilliseconds)}',
        );
        setState(() => _tab = 1);
      }
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    }
  }

  Future<void> _downloadOffline() async {
    final video = _video;
    if (video == null) return;
    if (ref.read(offlineDownloadControllerProvider).contains(video.id)) {
      showMessage(context, '正在下载，可在传输中心查看进度');
      return;
    }
    showMessage(context, '已开始离线下载');
    try {
      await ref
          .read(offlineDownloadControllerProvider.notifier)
          .download(video);
      if (mounted) showMessage(context, '已保存到本机离线内容');
    } catch (error) {
      if (mounted) {
        showMessage(
          context,
          error is ApiException ? error.message : '离线下载失败，请稍后重试。',
          error: true,
        );
      }
    }
  }
}

class _PlayerPane extends StatelessWidget {
  const _PlayerPane({
    required this.player,
    required this.controller,
    required this.loading,
    required this.onBack,
  });
  final Player player;
  final VideoController controller;
  final bool loading;
  final VoidCallback onBack;
  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 9,
    child: ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Video(
            controller: controller,
            fit: BoxFit.contain,
            controls: NoVideoControls,
          ),
          if (loading)
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          Align(
            alignment: Alignment.topCenter,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: onBack,
                      tooltip: '返回',
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () {},
                      tooltip: '更多播放选项',
                      icon: const Icon(
                        Icons.more_horiz_rounded,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Center(
            child: StreamBuilder<bool>(
              stream: player.stream.playing,
              initialData: player.state.playing,
              builder: (context, snapshot) => IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black.withValues(alpha: .58),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(58, 58),
                ),
                onPressed: () =>
                    snapshot.data == true ? player.pause() : player.play(),
                tooltip: snapshot.data == true ? '暂停' : '播放',
                icon: Icon(
                  snapshot.data == true
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 34,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 20, 8, 4),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: .72),
                    ],
                  ),
                ),
                child: StreamBuilder<Duration>(
                  stream: player.stream.position,
                  initialData: player.state.position,
                  builder: (context, snapshot) {
                    final position = snapshot.data ?? Duration.zero;
                    final duration = player.state.duration;
                    final max = duration.inMilliseconds <= 0
                        ? 1.0
                        : duration.inMilliseconds.toDouble();
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Slider(
                          value: position.inMilliseconds
                              .clamp(0, max.toInt())
                              .toDouble(),
                          max: max,
                          onChanged: (value) => player.seek(
                            Duration(milliseconds: value.round()),
                          ),
                        ),
                        Row(
                          children: [
                            Text(
                              formatDuration(position.inMilliseconds),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const Spacer(),
                            Text(
                              formatDuration(duration.inMilliseconds),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _DetailPane extends ConsumerWidget {
  const _DetailPane({
    required this.video,
    required this.player,
    required this.tab,
    required this.favorited,
    required this.onTab,
    required this.onFavorite,
    required this.onMarker,
    required this.onOffline,
  });
  final VideoRecord video;
  final Player player;
  final int tab;
  final bool favorited;
  final ValueChanged<int> onTab;
  final VoidCallback onFavorite;
  final VoidCallback onMarker;
  final VoidCallback onOffline;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: EdgeInsets.fromLTRB(
      MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
      17,
      MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
      28,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          video.title,
          style: context.text.titleLarge,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 5,
          children: [
            if (video.series.isNotEmpty)
              _Meta(
                text: video.series,
                icon: Icons.collections_bookmark_outlined,
              ),
            if (video.sourceName.isNotEmpty)
              _Meta(text: video.sourceName, icon: Icons.dns_outlined),
            _Meta(
              text: video.resolutionLabel,
              icon: Icons.high_quality_outlined,
            ),
            _Meta(text: video.durationLabel, icon: Icons.schedule_rounded),
          ],
        ),
        const SizedBox(height: 15),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _PlayerAction(
              icon: favorited ? Icons.star_rounded : Icons.star_outline_rounded,
              label: '收藏',
              active: favorited,
              onTap: onFavorite,
            ),
            _PlayerAction(
              icon: Icons.bookmark_add_outlined,
              label: '记住此刻',
              onTap: onMarker,
            ),
            _PlayerAction(
              icon: Icons.download_for_offline_outlined,
              label: '离线缓存',
              onTap: onOffline,
            ),
            _PlayerAction(
              icon: Icons.more_horiz_rounded,
              label: '更多',
              onTap: () => showMessage(context, '更多播放选项'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: context.colors.primaryContainer.withValues(alpha: .55),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(
                Icons.lock_outline_rounded,
                size: 17,
                color: context.colors.primary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '仅保存在你的 ImageFind 服务中',
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onPrimaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('逐字稿')),
            ButtonSegment(value: 1, label: Text('收藏时刻')),
            ButtonSegment(value: 2, label: Text('详情')),
          ],
          selected: {tab},
          onSelectionChanged: (value) => onTab(value.first),
          showSelectedIcon: false,
        ),
        const SizedBox(height: 14),
        if (tab == 0) _TranscriptTab(videoId: video.id, player: player),
        if (tab == 1) _MarkersTab(videoId: video.id, player: player),
        if (tab == 2) _InfoTab(video: video),
      ],
    ),
  );
}

class _Meta extends StatelessWidget {
  const _Meta({required this.text, required this.icon});
  final String text;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 15, color: context.colors.onSurfaceVariant),
      const SizedBox(width: 4),
      Text(
        text,
        style: context.text.bodySmall?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    ],
  );
}

class _PlayerAction extends StatelessWidget {
  const _PlayerAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: 66,
        minHeight: context.minTouch + 16,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            color: active
                ? context.colors.primary
                : context.colors.onSurfaceVariant,
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: context.text.bodySmall?.copyWith(
              color: active
                  ? context.colors.primary
                  : context.colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

class _TranscriptTab extends ConsumerWidget {
  const _TranscriptTab({required this.videoId, required this.player});
  final String videoId;
  final Player player;
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      FutureBuilder<List<TranscriptLine>>(
        future: ref.read(apiProvider).transcript(videoId),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: CircularProgressIndicator(),
              ),
            );
          if (snapshot.hasError)
            return EmptyState(
              icon: Icons.subtitles_off_outlined,
              title: '逐字稿暂不可用',
              message: '${snapshot.error}',
            );
          final lines = snapshot.data ?? const [];
          if (lines.isEmpty)
            return const EmptyState(
              icon: Icons.subtitles_outlined,
              title: '还没有逐字稿',
              message: '语音索引完成后会显示在这里。',
            );
          return GroupSurface(
            children: lines
                .map(
                  (line) => ListTile(
                    minTileHeight: context.minTouch,
                    leading: Text(
                      formatDuration(line.startMs),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    title: Text(line.text, style: context.text.bodyMedium),
                    onTap: () =>
                        player.seek(Duration(milliseconds: line.startMs)),
                  ),
                )
                .toList(),
          );
        },
      );
}

class _MarkersTab extends ConsumerStatefulWidget {
  const _MarkersTab({required this.videoId, required this.player});
  final String videoId;
  final Player player;
  @override
  ConsumerState<_MarkersTab> createState() => _MarkersTabState();
}

class _MarkersTabState extends ConsumerState<_MarkersTab> {
  late Future<List<MarkerRecord>> future = ref
      .read(apiProvider)
      .markers(widget.videoId);
  @override
  Widget build(BuildContext context) => FutureBuilder<List<MarkerRecord>>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done)
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(28),
            child: CircularProgressIndicator(),
          ),
        );
      if (snapshot.hasError)
        return EmptyState(
          icon: Icons.bookmark_border_rounded,
          title: '无法载入收藏时刻',
          message: '${snapshot.error}',
        );
      final items = snapshot.data ?? const [];
      if (items.isEmpty)
        return const EmptyState(
          icon: Icons.bookmark_add_outlined,
          title: '还没有收藏时刻',
          message: '播放到想记住的位置，再点击“记住此刻”。',
        );
      return GroupSurface(
        children: items
            .map(
              (item) => ListTile(
                minTileHeight: context.minTouch,
                title: Text(item.title),
                subtitle: Text(
                  formatDuration(item.positionMs),
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                trailing: IconButton(
                  onPressed: () async {
                    await ref
                        .read(apiProvider)
                        .deleteMarker(widget.videoId, item.id);
                    setState(
                      () => future = ref
                          .read(apiProvider)
                          .markers(widget.videoId),
                    );
                  },
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
                onTap: () =>
                    widget.player.seek(Duration(milliseconds: item.positionMs)),
              ),
            )
            .toList(),
      );
    },
  );
}

class _InfoTab extends StatelessWidget {
  const _InfoTab({required this.video});
  final VideoRecord video;
  @override
  Widget build(BuildContext context) => GroupSurface(
    children: [
      AppListTile(
        icon: Icons.title_rounded,
        title: '标题',
        subtitle: video.title,
        onTap: () => showMessage(context, '编辑视频标题'),
      ),
      AppListTile(
        icon: Icons.collections_bookmark_outlined,
        title: '系列',
        subtitle: video.series.isEmpty ? '未整理' : video.series,
        onTap: () => showMessage(context, '编辑视频系列'),
      ),
      AppListTile(
        icon: Icons.dns_outlined,
        title: '来源',
        subtitle:
            '${video.sourceName.isEmpty ? '未知来源' : video.sourceName} · ${video.width}×${video.height}',
      ),
      AppListTile(
        icon: Icons.tag_outlined,
        title: '标签',
        subtitle: video.tags.isEmpty ? '暂无标签' : video.tags.join(' · '),
        onTap: () => showMessage(context, '编辑视频标签'),
      ),
    ],
  );
}
