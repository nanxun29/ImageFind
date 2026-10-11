import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../api.dart';
import '../direct_media.dart';
import '../media_engine.dart';
import '../models.dart';
import '../player_surface.dart';
import '../offline_actions.dart';
import '../state.dart';
import '../theme.dart';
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
  late Player _player;
  late VideoController _controller;
  StreamSubscription<String>? _errorSubscription;
  StreamSubscription<PlayerLog>? _outputErrors;
  int _mediaGeneration = 0;
  Timer? _progressTimer;
  DirectPlaybackSession? _directSession;
  VideoRecord? _video;
  bool _loading = true;
  bool _engineReady = false;
  String? _engineError;
  bool _handlingPlaybackError = false;
  bool _directRetryAttempted = false;
  bool _serverPlayback = false;
  bool _favorited = false;
  bool _fullscreen = false;
  GlobalKey _surfaceKey = GlobalKey();
  bool _surfaceOutput = false;
  bool _switchingRenderer = false;
  String? _playbackError;
  Media? _currentMedia;
  Timer? _firstFrameTimer;

  /// 0 = 收藏时刻，1 = 详情。
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _video = widget.initialVideo;
    _favorited = _video?.favorited ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  Future<void> _initialize() async {
    try {
      final api = ref.read(apiProvider);
      final offline = await ref
          .read(offlineDatabaseProvider)
          .downloadFor(widget.videoId);
      final useOffline =
          offline?.status == 'completed' &&
          offline != null &&
          await File(offline.localPath).exists();
      if (!mounted) return;
      if (!useOffline && (_video == null || _video!.sourceMode.isEmpty)) {
        _video = await api.video(widget.videoId);
      }
      if (!mounted) return;
      _video ??= VideoRecord(
        id: widget.videoId,
        title: offline?.title ?? '视频详情',
        durationMs: 0,
      );
      _favorited = _video!.favorited;
      if (!await _startEngine()) return;
      _listenPlayer();
      if (useOffline) {
        await _openMedia(Media(offline.localPath));
      } else if (!{'direct', 'encrypted'}.contains(_video!.sourceMode)) {
        await _openServerPlayback();
      } else {
        await _openDirectPlayback();
      }
      if (!mounted) return;
      if (widget.startMs > 0)
        await _player.seek(Duration(milliseconds: widget.startMs));
      _progressTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) => _saveProgress(),
      );
    } catch (error) {
      if (mounted) setState(() => _playbackError = '播放失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    setState(() => _fullscreen = next);
    await SystemChrome.setEnabledSystemUIMode(
      next ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    await SystemChrome.setPreferredOrientations(
      next
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : DeviceOrientation.values,
    );
  }

  /// Starts the native media engine (lazily, off the app startup path) and only
  /// then creates the [Player].
  ///
  /// Creating a `Player` before the engine is up throws or hangs inside
  /// `package:media_kit`; doing it here keeps that risk out of `main()`.
  void _listenPlayer() {
    _errorSubscription = _player.stream.error.listen((message) {
      if (message.isNotEmpty) unawaited(_handlePlaybackError(message));
    });
    _outputErrors = _player.stream.log.listen((entry) {
      final text = entry.text.toLowerCase();
      if (entry.level == 'error' &&
          (text.contains('video_out') ||
              text.contains('video output initialization failed') ||
              text.contains('failed initializing any suitable gpu context'))) {
        _firstFrameTimer?.cancel();
        if (Platform.isAndroid &&
            !_surfaceOutput &&
            !_switchingRenderer &&
            _currentMedia != null) {
          unawaited(
            _switchRenderer(surface: true).catchError((Object error) {
              if (mounted) setState(() => _playbackError = '画面直出失败：$error');
            }),
          );
          return;
        }
        if (mounted)
          setState(
            () => _playbackError =
                '视频画面输出失败，请尝试兼容解码或服务器兼容预览。\n${entry.text.trim()}',
          );
      }
    });
  }

  Future<void> _switchRenderer({
    required bool surface,
    bool software = false,
    Duration? position,
  }) async {
    if (_switchingRenderer || _currentMedia == null) return;
    _switchingRenderer = true;
    final media = _currentMedia!;
    final saved = position ?? _player.state.position;
    final previous = _player;
    var previousDisposed = false;
    await _errorSubscription?.cancel();
    await _outputErrors?.cancel();
    if (!mounted) {
      _switchingRenderer = false;
      return;
    }
    try {
      _surfaceOutput = surface;
      _player = Player(
        configuration: const PlayerConfiguration(bufferSize: 32 * 1024 * 1024),
      );
      _controller = createPlaybackVideoController(
        _player,
        surfaceOutput: surface,
        softwareDecode: software,
      );
      _listenPlayer();
      if (!mounted) {
        await _player.dispose();
        return;
      }
      setState(() {
        _surfaceKey = GlobalKey();
        _loading = true;
        _playbackError = null;
      });
      // Detach the old texture before destroying its native Surface.
      await WidgetsBinding.instance.endOfFrame;
      previousDisposed = true;
      await previous.dispose();
      if (!mounted) return;
      await _openMedia(media);
      if (saved > Duration.zero) await _player.seek(saved);
    } finally {
      if (!previousDisposed) await previous.dispose();
      _switchingRenderer = false;
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _startEngine() async {
    if (_engineReady) return true;
    try {
      await ensureMediaEngine();
    } on MediaEngineException catch (error) {
      if (mounted) {
        setState(() {
          _engineError = error.message;
          _loading = false;
        });
      }
      return false;
    }
    if (!mounted) return false;
    _player = Player(
      configuration: const PlayerConfiguration(bufferSize: 32 * 1024 * 1024),
    );
    _controller = createPlaybackVideoController(_player);
    setState(() {
      _engineReady = true;
      _engineError = null;
    });
    return true;
  }

  Future<void> _retryEngine() async {
    if (_engineReady || _loading) return;
    setState(() {
      _engineError = null;
      _loading = true;
    });
    await _initialize();
  }

  Future<bool> _allowInsecureEncryptedAccess(bool encrypted) async {
    return confirmInsecureEncryptedAccess(context, ref, encrypted: encrypted);
  }

  Future<void> _openDirectPlayback({Duration? position}) async {
    final api = ref.read(apiProvider);
    if (!await _allowInsecureEncryptedAccess(
      _video?.sourceMode == 'encrypted',
    )) {
      throw const ApiException('已取消不安全的加密直连。');
    }
    final manifest = await api.createDirectAccess(
      widget.videoId,
      purpose: 'playback',
    );
    await _directSession?.close();
    _directSession = null;
    Media media;
    if (manifest.encrypted) {
      late final DirectPlaybackSession session;
      try {
        session = await DirectPlaybackSession.start(
          manifest: manifest,
          refresh: () =>
              api.createDirectAccess(widget.videoId, purpose: 'playback'),
        );
      } on DirectMediaException catch (error) {
        throw ApiException(error.message, statusCode: error.statusCode);
      }
      _directSession = session;
      media = Media(session.uri.toString());
    } else {
      media = Media(manifest.url, httpHeaders: manifest.headers);
    }
    if (!mounted) {
      await _directSession?.close();
      return;
    }
    setState(() => _playbackError = null);
    _serverPlayback = false;
    await _openMedia(media);
    if (position != null && position > Duration.zero) {
      await _player.seek(position);
    }
  }

  Future<void> _openServerPlayback({Duration? position}) async {
    final api = ref.read(apiProvider);
    await _directSession?.close();
    _directSession = null;
    if (!mounted) return;
    setState(() => _playbackError = null);
    _serverPlayback = true;
    await _openMedia(
      Media(
        api.streamUri(_video!, proxy: true).toString(),
        httpHeaders: api.mediaHeaders,
      ),
    );
    if (position != null && position > Duration.zero) {
      await _player.seek(position);
    }
  }

  Future<void> _openMedia(Media media) async {
    _currentMedia = media;
    final generation = ++_mediaGeneration;
    _firstFrameTimer?.cancel();
    _firstFrameTimer = Timer(const Duration(seconds: 18), () {
      if (mounted) setState(() => _playbackError = '视频尚未显示画面，可重试或切换兼容解码');
    });
    unawaited(
      Future.wait([
            _controller.waitUntilFirstFrameRendered,
            // The native resize/texture callback can precede a failing video output.
            // Require actual playback progress too, including after opening again.
            _player.stream.position.firstWhere(
              (value) => value > Duration.zero,
            ),
          ])
          .then((_) {
            if (generation == _mediaGeneration) {
              _firstFrameTimer?.cancel();
              if (mounted && _playbackError == '视频尚未显示画面，可重试或切换兼容解码') {
                setState(() => _playbackError = null);
              }
            }
          })
          .catchError((Object _) {}),
    );
    await _player.open(media, play: true);
  }

  Future<void> _openHlsFallback() async {
    final api = ref.read(apiProvider);
    await _directSession?.close();
    _directSession = null;
    _serverPlayback = true;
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

  Future<void> _handlePlaybackError(String message) async {
    if (_switchingRenderer) return;
    if (mounted)
      setState(() {
        _playbackError = message;
        _loading = false;
      });
    if (_handlingPlaybackError || !mounted) return;
    _handlingPlaybackError = true;
    final position = _player.state.position;
    try {
      if (!_serverPlayback && !_directRetryAttempted) {
        _directRetryAttempted = true;
        try {
          await _openDirectPlayback(position: position);
          return;
        } catch (_) {}
      }
      await _offerPlaybackFallback(position: position);
    } finally {
      _handlingPlaybackError = false;
    }
  }

  Future<void> _offerPlaybackFallback({Duration? position}) async {
    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('播放方式'),
        content: Text(_playbackError ?? '可重试当前视频，或选择服务器兼容预览。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (_currentMedia != null && _player.platform is NativePlayer)
            TextButton(
              onPressed: () => Navigator.pop(context, 'software'),
              child: const Text('兼容解码'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'hls'),
            child: const Text('服务器兼容预览'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'proxy'),
            child: const Text('经服务器播放'),
          ),
          if (Platform.isAndroid && _currentMedia != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 'surface'),
              child: const Text('画面直出'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'retry'),
            child: const Text('重新播放'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    setState(() {
      _playbackError = null;
      _loading = true;
    });
    try {
      if (action == 'software') {
        final saved = position ?? _player.state.position;
        await _switchRenderer(surface: false, software: true, position: saved);
      } else if (action == 'surface') {
        await _switchRenderer(surface: true, position: position);
      } else if (action == 'retry') {
        _directRetryAttempted = false;
        if ({'direct', 'encrypted'}.contains(_video?.sourceMode)) {
          await _openDirectPlayback(position: position);
        } else {
          await _openServerPlayback(position: position);
        }
      } else if (action == 'proxy') {
        await _openServerPlayback(position: position);
      } else if (action == 'hls') {
        await _openHlsFallback();
      }
    } catch (error) {
      if (mounted) setState(() => _playbackError = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveProgress({bool completed = false}) async {
    if (_video == null || !_engineReady) return;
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
    if (_fullscreen) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(
        SystemChrome.setPreferredOrientations(DeviceOrientation.values),
      );
    }
    _progressTimer?.cancel();
    _firstFrameTimer?.cancel();
    _errorSubscription?.cancel();
    _outputErrors?.cancel();
    _saveProgress();
    final directSession = _directSession;
    if (directSession != null) unawaited(directSession.close());
    if (_engineReady) _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video =
        _video ??
        widget.initialVideo ??
        VideoRecord(id: widget.videoId, title: '视频详情', durationMs: 0);
    final player = _engineReady
        ? PlayerSurface(
            key: _surfaceKey,
            title: video.title,
            fullscreen: _fullscreen,
            error: _playbackError,
            onFullscreen: () => unawaited(_toggleFullscreen()),
            onRecovery: () => unawaited(
              _offerPlaybackFallback(position: _player.state.position),
            ),
            player: _player,
            controller: _controller,
            loading: _loading,
            knownDurationMs: video.durationMs,
            onBack: () {
              if (_fullscreen) {
                unawaited(_toggleFullscreen());
              } else {
                Navigator.of(context).maybePop();
              }
            },
          )
        : _EngineGatePane(
            error: _engineError ?? _playbackError,
            onRetry: _retryEngine,
            onBack: () {
              if (_fullscreen) {
                unawaited(_toggleFullscreen());
              } else {
                Navigator.of(context).maybePop();
              }
            },
          );
    final detail = _engineReady
        ? _DetailPane(
            video: video,
            player: _player,
            tab: _tab,
            favorited: _favorited,
            onTab: (value) => setState(() => _tab = value),
            onFavorite: _toggleFavorite,
            onMarker: _addMarker,
            onOffline: _downloadOffline,
          )
        : null;
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) unawaited(_toggleFullscreen());
      },
      child: Scaffold(
        backgroundColor: _fullscreen
            ? Colors.black
            : Theme.of(context).scaffoldBackgroundColor,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (_fullscreen) return player;
              final details = detail == null
                  ? const SizedBox.shrink()
                  : SingleChildScrollView(child: detail);
              if (constraints.maxWidth >= 840) {
                return Row(
                  children: [
                    Expanded(flex: 6, child: player),
                    Expanded(flex: 5, child: details),
                  ],
                );
              }
              final aspect = video.width > 0 && video.height > 0
                  ? video.width / video.height
                  : 16 / 9;
              final height = (constraints.maxWidth / aspect).clamp(
                200.0,
                constraints.maxHeight * .55 < 200
                    ? 200.0
                    : constraints.maxHeight * .55,
              );
              return Column(
                children: [
                  SizedBox(height: height, child: player),
                  Expanded(child: details),
                ],
              );
            },
          ),
        ),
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
    if (!_engineReady) return;
    try {
      await ref
          .read(apiProvider)
          .addMarker(widget.videoId, _player.state.position.inMilliseconds);
      if (mounted) {
        showMessage(
          context,
          '已记住 ${formatDuration(_player.state.position.inMilliseconds)}',
        );
        setState(() => _tab = 0);
      }
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    }
  }

  Future<void> _downloadOffline() async {
    final video = _video;
    if (video == null) return;
    await downloadOfflineWithFallback(context, ref, video);
  }
}

/// Placeholder shown while the native media engine starts, or when it failed.
///
/// Keeps the screen (and the whole app) usable instead of blocking on
/// `package:media_kit` initialization.
class _EngineGatePane extends StatelessWidget {
  const _EngineGatePane({
    required this.error,
    required this.onRetry,
    required this.onBack,
  });

  final String? error;
  final Future<void> Function() onRetry;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final failure = error;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: Colors.black,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: failure == null
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(height: 14),
                      Text(
                        '正在准备播放器…',
                        style: TextStyle(color: Colors.white70, fontSize: 14),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Colors.white70,
                        size: 30,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        failure,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton(
                            onPressed: onRetry,
                            child: const Text('重试'),
                          ),
                          TextButton(
                            onPressed: onBack,
                            child: const Text(
                              '返回',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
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
            ButtonSegment(value: 0, label: Text('收藏时刻')),
            ButtonSegment(value: 1, label: Text('详情')),
          ],
          selected: {tab},
          onSelectionChanged: (value) => onTab(value.first),
          showSelectedIcon: false,
        ),
        const SizedBox(height: 14),
        if (tab == 0) _MarkersTab(videoId: video.id, player: player),
        if (tab == 1) _InfoTab(video: video),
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
