import '../transfer_cover.dart';
import '../seek_coordinator.dart';
import '../playback_preferences.dart';
import '../playback_preparation.dart';
import '../playback_cache.dart';
import '../back_navigation.dart';
import '../overlay_sheet.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../api.dart';
import '../direct_media.dart';
import '../media_engine.dart';
import '../models.dart';
import '../playback_information.dart';
import '../player_surface.dart';
import '../playback_resume.dart';
import '../playback_seek.dart';
import '../playback_readiness.dart';
import '../playback_quality.dart';
import '../offline_actions.dart';
import '../offline_database.dart';
import '../state.dart';
import '../theme.dart';
import '../transfer_host.dart';
import '../widgets.dart';
import '../video_actions.dart';
import 'video_editor.dart';
import 'video_cover.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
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
    this.offlineOnly = false,
  });
  final bool offlineOnly;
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
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  final _preparation = PlaybackPreparation();
  CachedPlaybackStream? _cachedStream;
  Timer? _prepareTimer;
  bool _foreground = true;
  StreamSubscription<Map<String, dynamic>>? _preparationTransfers;
  late String _videoId;
  bool _changingEpisode = false;
  bool _offlineCompatibilityTried = false;
  Duration? _requestedStart;
  bool? _orientationLandscape;
  SharedPreferences? _progressPreferences;
  String? _progressKey;
  late Player _player;
  late VideoController _controller;
  StreamSubscription<String>? _errorSubscription;
  StreamSubscription<PlayerLog>? _outputErrors;
  int _mediaGeneration = 0;
  Timer? _progressTimer;
  PlaybackQualityClient? _qualityClient;
  PlaybackQualityClient? _previewClient;
  StreamSubscription<bool>? _qualityCompleted;
  StreamSubscription<bool>? _transferPlayback;
  String _quality = 'original';
  List<String> _qualities = ['original'];
  int _qualityOffsetMs = 0;
  bool _qualityBusy = false;
  String? _qualityError;
  String _qualityRetry = 'original';
  Future<void> _qualityCommit = Future.value();
  Duration get _sourcePosition =>
      _player.state.position + Duration(milliseconds: _qualityOffsetMs);

  String? _directUrl;
  DirectPlaybackSession? _directSession;
  VideoRecord? _video;
  bool _loading = true;
  bool _offlinePlayback = false;
  String _preferredRoute = 'direct';
  List<VideoRecord> _episodes = [];
  String? _episodeError;
  String get _routeKey => 'playback-route:${ref.read(apiProvider).serverRoot}';
  bool _engineReady = false;
  String? _engineError;
  bool _handlingPlaybackError = false;
  bool _directRetryAttempted = false;
  bool _serverPlayback = false;
  bool _favorited = false;
  bool _fullscreen = false;
  int _quarterTurns = 0;
  double? _decodedAspect;
  StreamSubscription<VideoParams>? _videoDimensions;
  double get _displayAspect {
    final video = _video ?? widget.initialVideo;
    final aspect =
        _decodedAspect ??
        (video != null && video.width > 0 && video.height > 0
            ? video.width / video.height
            : 16 / 9);
    return _quarterTurns.isOdd ? 1 / aspect : aspect;
  }

  Future<void> _orientFullscreen() async {
    if (!mounted) return;
    await SystemChrome.setPreferredOrientations(
      !_fullscreen
          ? DeviceOrientation.values
          : (_orientationLandscape ?? (_displayAspect >= 1))
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown],
    );
  }

  GlobalKey _surfaceKey = GlobalKey();
  bool _surfaceOutput = false;
  bool _switchingRenderer = false;
  String? _playbackError;
  Media? _currentMedia;
  PlaybackReadiness? _readiness;
  bool _bufferConfigured = false;
  bool _waitingForMedia = false;
  Duration? _seekTarget;
  bool _cachedSeek = false;
  Duration? _stablePosition;
  StreamSubscription<Duration>? _positionUpdates;
  Timer? _seekDeadline, _readDeadline, _pausedSeekProbe;
  bool _probingPausedSeek = false;
  StreamSubscription<bool>? _bufferingUpdates;
  int _seekRequest = 0;
  DateTime? _mediaOpenedAt;
  DateTime? _mediaReadyAt;
  Timer? _firstFrameTimer;
  Timer? _decodeSampleTimer;
  String? _decoder;
  int? _decoderDroppedFrames;
  bool _qualityHintShown = false;

  /// 0 = 收藏时刻，1 = 详情。
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(playbackPreferencesProvider, (_, next) {
      _preparation.cancel();
      _schedulePreparation();
    });
    _preparationTransfers = AndroidTransferHost.instance.changes.stream.listen((
      snapshot,
    ) {
      if ((snapshot['active'] as num? ?? 0) > 0)
        _preparation.cancel();
      else
        _schedulePreparation();
    });
    _videoId = widget.videoId;
    _video = widget.initialVideo;
    _episodes = widget.queue.where((v) => !v.isImage).toList();
    _offlinePlayback = widget.offlineOnly;
    if (widget.offlineOnly) _tab = 1;
    _favorited = _video?.favorited ?? false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  Future<void> _initialize() async {
    try {
      final api = ref.read(apiProvider);
      _progressApi = api;
      _progressPreferences = await SharedPreferences.getInstance();
      _progressKey = 'playback:${api.serverRoot}:$_videoId';
      if (!mounted) return;
      OfflineEntry? offline;
      Object? offlineError;
      try {
        offline = await ref.read(offlineDatabaseProvider).downloadFor(_videoId);
      } catch (error) {
        offlineError = error;
        if (mounted && !widget.offlineOnly) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('离线存储暂不可用，正在尝试在线播放')));
        }
      }
      final providedPath = widget.localSources[_videoId];
      final hasProvided =
          providedPath != null &&
          (providedPath.startsWith('content://') ||
              await File(
                Uri.tryParse(providedPath)?.scheme == 'file'
                    ? Uri.parse(providedPath).toFilePath()
                    : providedPath,
              ).exists());
      final useOffline =
          hasProvided ||
          offline?.status == 'completed' &&
              offline != null &&
              await File(
                Uri.tryParse(offline.localPath)?.scheme == 'file'
                    ? Uri.parse(offline.localPath).toFilePath()
                    : offline.localPath,
              ).exists();
      if (!mounted) return;
      if (widget.offlineOnly && !useOffline) {
        throw StateError('本机缓存不可用，请联网后重新下载');
      }
      _offlinePlayback = useOffline;
      if (useOffline) _tab = 1;
      if (!useOffline && widget.collectionId != null)
        unawaited(_loadEpisodes());
      if (!useOffline) {
        _preferredRoute =
            await ref.read(secureStorageProvider).read(key: _routeKey) ??
            'direct';
        try {
          _video = await api.video(_videoId, force: true);
          if (api.networkUnavailable.value) {
            throw StateError('当前离线，此视频尚未下载到本机。请联网后播放或下载。');
          }
        } catch (error) {
          if (offlineError != null) {
            throw StateError('离线存储暂不可用，且无法连接服务器。请联网后重试');
          }
          rethrow;
        }
      }
      if (!useOffline &&
          widget.collectionId == null &&
          !{'uploads', 'downloads'}.contains(widget.queueOrigin) &&
          widget.queue.length <= 1 &&
          _video?.collectionId != null)
        unawaited(_loadEpisodes());
      if (!mounted) return;
      Map<String, dynamic>? cachedProgress, pendingProgress;
      if (api.offlineNamespace != null) {
        cachedProgress = await api.offlineCatalog?.record(
          api.offlineNamespace!,
          _videoId,
        );
        pendingProgress = await api.offlineCatalog?.progress(
          api.offlineNamespace!,
          _videoId,
        );
        if (useOffline && _video == null && cachedProgress != null)
          _video = VideoRecord.fromJson(cachedProgress);
      }
      _video ??= VideoRecord(
        id: _videoId,
        title: offline?.title ?? '视频详情',
        durationMs: 0,
      );
      _favorited = _video!.favorited;
      if (!await _startEngine()) return;
      _listenPlayer();
      _offlinePlayback = useOffline;
      if (!useOffline) {
        _qualityClient ??= PlaybackQualityClient(api);
        unawaited(
          api
              .getMap('videos/$_videoId/qualities')
              .then((value) {
                if (mounted)
                  setState(
                    () => _qualities = ((value['items'] as List?) ?? [])
                        .map((item) => '${(item as Map)['id']}')
                        .toList(),
                  );
              })
              .catchError((Object _) {}),
        );
      }
      final baseline = cachedProgress?['last_played_at'];
      // The forced detail read refreshes the catalog baseline. A newer server
      // state, including a cleared history, takes precedence over stale events.
      final pendingMatches =
          pendingProgress != null &&
          (useOffline || pendingProgress['baseline'] == baseline);
      if (!useOffline && !pendingMatches && pendingProgress != null) {
        await api.offlineCatalog?.discard(
          api.offlineNamespace!,
          pendingProgress,
        );
      }
      if (!mounted) return;
      final resumeMs = playbackResumeMs(
        requestedMs: _requestedStart?.inMilliseconds ?? widget.startMs,
        savedMs: pendingMatches
            ? (pendingProgress['position_ms'] as num?)?.toInt() ?? 0
            : useOffline
            ? (cachedProgress?['progress_ms'] as num?)?.toInt() ??
                  _progressPreferences?.getInt(_progressKey!) ??
                  0
            : _video!.progressMs,
        completed: pendingMatches
            ? pendingProgress['completed'] == 1
            : useOffline
            ? (cachedProgress?['completed'] == true ||
                  cachedProgress?['completed'] == 1)
            : _video!.completed,
        durationMs: _video!.durationMs,
      );
      final start = Duration(milliseconds: resumeMs);
      if (useOffline) {
        final localPath = hasProvided ? providedPath : offline!.localPath;
        final path = Uri.tryParse(localPath)?.scheme == 'file'
            ? Uri.parse(localPath).toFilePath()
            : localPath;
        // Legacy downloads may have no cached duration. Probe before restoring.
        await _openMedia(
          Media(path, start: _video!.durationMs > 0 ? start : Duration.zero),
        );
        if (_video!.durationMs <= 0 &&
            start > Duration.zero &&
            _player.state.duration > start) {
          await _seekSource(start);
        }
      } else if (_preferredRoute == 'proxy' ||
          !{'direct', 'encrypted'}.contains(_video!.sourceMode)) {
        await _openServerPlayback(position: start);
      } else {
        try {
          await _openDirectPlayback(position: start);
          if (_playbackError != null) throw ApiException(_playbackError!);
        } catch (_) {
          if (!mounted) return;
          await _openServerPlayback(position: start);
        }
      }
      if (!mounted) return;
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

  Future<void> _loadEpisodes() async {
    try {
      if (widget.collectionLevel) {
        final episodes = <VideoRecord>[];
        String? cursor;
        final cursors = <String>{};
        do {
          final page = await ref
              .read(apiProvider)
              .getMap(
                'collections/${widget.collectionId ?? _video?.collectionId}/directory',
                query: {
                  'parent_id': widget.collectionParentId?.isNotEmpty == true
                      ? widget.collectionParentId
                      : null,
                  'sort': widget.collectionSort,
                  'descending': widget.collectionDescending,
                  'media_type': 'video',
                  'cursor': cursor,
                },
              );
          if (!mounted) return;
          episodes.addAll(
            asJsonList(page['items'])
                .where((i) => i['video'] != null)
                .map(
                  (i) =>
                      VideoRecord.fromJson(i['video'] as Map<String, dynamic>),
                ),
          );
          cursor = page['next_cursor'] as String?;
        } while (cursor != null && cursors.add(cursor));
        if (mounted)
          setState(() {
            _episodes = episodes;
            _episodeError = null;
          });
        return;
      }
      final episodes = <VideoRecord>[];
      final cursors = <String>{};
      String? cursor;
      do {
        final page = await ref
            .read(apiProvider)
            .videosPage(
              cursor: cursor,
              query: {
                'collection_id': widget.collectionId ?? _video?.collectionId,
                'sort': 'collection',
              },
            );
        if (!mounted) return;
        final known = episodes.map((e) => e.id).toSet();
        episodes.addAll(page.items.where((e) => known.add(e.id)));
        cursor = page.nextCursor;
      } while (cursor != null && cursors.add(cursor));
      if (mounted)
        setState(() {
          _episodes = episodes;
          _episodeError = null;
        });
      _schedulePreparation();
    } catch (error) {
      if (mounted) setState(() => _episodeError = '$error');
    }
  }

  void _episode(int delta) {
    final index = _episodes.indexWhere((v) => v.id == _videoId);
    final next = index + delta;
    if (index < 0 || next < 0 || next >= _episodes.length) return;
    unawaited(_changeEpisode(_episodes[next]));
  }

  Future<void> _changeEpisode(VideoRecord video) async {
    if (_changingEpisode || video.id == _videoId) return;
    _changingEpisode = true;
    _preparation.cancel();
    _prepareTimer?.cancel();
    try {
      if (widget.offlineOnly && !widget.localSources.containsKey(video.id)) {
        final local = await ref
            .read(offlineDatabaseProvider)
            .downloadFor(video.id);
        if (local?.status != 'completed' ||
            !await File(local!.localPath).exists()) {
          if (mounted) showMessage(context, '下一项尚未下载到本机');
          return;
        }
      }
      await _saveProgress();
      await _cachedStream?.close();
      _cachedStream = null;
      _progressTimer?.cancel();
      _readDeadline?.cancel();
      _seekDeadline?.cancel();
      _readiness?.dispose();
      _mediaGeneration++;
      _seekCoordinator?.close();
      await _directSession?.close();
      _directSession = null;
      await _qualityClient?.close();
      await _previewClient?.close();
      _qualityClient = _previewClient = null;
      if (!mounted) return;
      setState(() {
        _videoId = video.id;
        _video = video;
        _requestedStart = Duration.zero;
        _loading = true;
        _seekTarget = null;
        _stablePosition = null;
        _playbackError = _qualityError = null;
        _quality = 'original';
        _qualityOffsetMs = 0;
        _qualities = ['original'];
        _directRetryAttempted = false;
        _offlineCompatibilityTried = false;
        _decodedAspect = null;
      });
      await _initialize();
    } finally {
      _changingEpisode = false;
    }
  }

  void _schedulePreparation() {
    _prepareTimer?.cancel();
    if (!mounted || !_engineReady || _offlinePlayback || _quality != 'original')
      return;
    _prepareTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || _changingEpisode) return;
      if (_player.state.buffering || _seekTarget != null || _loading) {
        _schedulePreparation();
        return;
      }
      final index = _episodes.indexWhere((v) => v.id == _videoId);
      if (index < 0 || index + 1 >= _episodes.length) return;
      final settings = ref.read(playbackPreferencesProvider);
      unawaited(
        _preparation.prepare(
          ref.read(apiProvider),
          _episodes[index + 1],
          _preferredRoute == 'proxy' ||
              !{
                'direct',
                'encrypted',
              }.contains(_episodes[index + 1].sourceMode),
          settings,
          () =>
              mounted &&
              !_loading &&
              _seekTarget == null &&
              !_player.state.buffering &&
              (_foreground || settings['background'] == true) &&
              (AndroidTransferHost.instance.snapshot['active'] as num? ?? 0) ==
                  0,
        ),
      );
    });
  }

  Future<void> _showQueue() {
    final items = _episodes.isEmpty ? [_video!] : _episodes;
    final index = items.indexWhere((v) => v.id == _videoId);
    final scroll = ScrollController(
      initialScrollOffset: (index * 72.0 - 72).clamp(0, double.infinity),
    );
    final sidePanel =
        _fullscreen &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    Future<void> present(WidgetBuilder builder) => sidePanel
        ? showDialog<void>(
            context: context,
            builder: (dialogContext) => Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: MediaQuery.sizeOf(
                  dialogContext,
                ).width.clamp(0, 420).toDouble(),
                child: Material(child: builder(dialogContext)),
              ),
            ),
          )
        : showAppBottomSheet<void>(
            context: context,
            useSafeArea: true,
            builder: builder,
          );
    return present(
      (sheetContext) => Consumer(
        builder: (sheetContext, ref, _) {
          final masked = ref.watch(maskCoversProvider).valueOrNull ?? true;
          return SizedBox(
            height:
                MediaQuery.sizeOf(sheetContext).height * (sidePanel ? 1 : .65),
            child: Column(
              children: [
                ListTile(
                  title: Text(switch (widget.queueOrigin) {
                    'uploads' => '上传队列',
                    'downloads' => '下载队列',
                    _ => '播放队列',
                  }),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scroll,
                    itemCount: items.length,
                    itemExtent: 72,
                    itemBuilder: (_, i) {
                      final item = items[i];
                      return ListTile(
                        leading: SizedBox(
                          width: 64,
                          height: 40,
                          child: TransferCover(
                            api: ref.read(apiProvider),
                            videoId: item.id.startsWith('upload:')
                                ? null
                                : item.id,
                            url: item.thumbnailUrl,
                            localPath: widget.localSources[item.id],
                            resolveLocalPath: () async =>
                                (await ref
                                        .read(offlineDatabaseProvider)
                                        .downloadFor(item.id))
                                    ?.localPath,
                            masked: masked,
                            offlineOnly: _offlinePlayback,
                          ),
                        ),
                        selected: item.id == _videoId,
                        title: Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: item.durationMs > 0
                            ? Text(formatDuration(item.durationMs))
                            : null,
                        onTap: () {
                          Navigator.pop(sheetContext);
                          unawaited(_changeEpisode(item));
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(scroll.dispose);
  }

  Future<void> _orientationChange = Future.value();
  Future<void> _toggleOrientation() => _orientationChange = _orientationChange
      .catchError((_) {})
      .then((_) async {
        if (!mounted) return;
        _orientationLandscape =
            !(_orientationLandscape ?? (_displayAspect >= 1));
        if (!_fullscreen)
          await _setFullscreen(true);
        else
          await _orientFullscreen();
      });

  Stopwatch? _seekRecoveryWatch;
  LatestSeekCoordinator? _seekCoordinator;
  Future<void> _seekSource(Duration position) {
    if (!_engineReady || _waitingForMedia || _seekCoordinator == null)
      return Future.value();
    final duration =
        _qualityClient?.active?.durationMs ??
        _player.state.duration.inMilliseconds;
    position = Duration(
      milliseconds: position.inMilliseconds.clamp(
        0,
        duration > 0 ? duration - 1 : 1 << 40,
      ),
    );
    _preparation.cancel();
    _prepareTimer?.cancel();
    _seekRequest++;
    final request = _seekRequest, generation = _mediaGeneration;
    if (const bool.fromEnvironment('IMAGEFIND_PLAYBACK_DIAGNOSTICS'))
      _seekRecoveryWatch = Stopwatch()..start();
    if (mounted)
      setState(() {
        _seekTarget = position;
        _playbackError = null;
        _cachedSeek = false;
      });
    _seekDeadline?.cancel();
    _pausedSeekProbe?.cancel();
    return _seekCoordinator!.submit(position).catchError((Object error) {
      if (mounted &&
          request == _seekRequest &&
          generation == _mediaGeneration) {
        _seekDeadline?.cancel();
        setState(() {
          _seekTarget = null;
          _cachedSeek = false;
          _playbackError = '跳转未完成，请重试';
        });
      }
    });
  }

  void _armSeekDeadline(int request, int generation) {
    _seekDeadline?.cancel();
    _seekDeadline = Timer(const Duration(seconds: 15), () {
      if (!mounted ||
          request != _seekRequest ||
          generation != _mediaGeneration ||
          _seekTarget == null)
        return;
      _finishSeek();
      if (_seekTarget == null) return;
      if (const bool.fromEnvironment('IMAGEFIND_PLAYBACK_DIAGNOSTICS'))
        debugPrint(
          'playback_seek_timeout request=$request target=$_seekTarget position=${_player.state.position} buffering=${_player.state.buffering}',
        );
      setState(() {
        _seekTarget = null;
        _cachedSeek = false;
        _playbackError = '跳转未完成，请重试';
      });
    });
  }

  void _finishSeek({bool decoderReady = false}) {
    final target = _seekTarget;
    if (target == null ||
        !playbackSeekSettled(
          target: target,
          position: _sourcePosition,
          duration:
              _player.state.duration + Duration(milliseconds: _qualityOffsetMs),
          buffering: _player.state.buffering && !decoderReady,
          completed: _player.state.completed,
        ))
      return;
    _seekDeadline?.cancel();
    _pausedSeekProbe?.cancel();
    if (_seekRecoveryWatch != null) {
      debugPrint(
        'playback_seek_recovered elapsed_ms=${_seekRecoveryWatch!.elapsedMilliseconds}',
      );
      _seekRecoveryWatch = null;
    }
    _stablePosition = _sourcePosition;
    setState(() {
      _seekTarget = null;
      _cachedSeek = false;
    });
    unawaited(_saveProgress());
    _schedulePreparation();
  }

  Future<void> _applySeekSource(Duration position) async {
    final generation = _mediaGeneration;
    _armSeekDeadline(_seekRequest, generation);
    final preview = _previewClient?.active;
    if (preview != null && position.inMilliseconds < preview.startMs) {
      await _openHlsFallback(position: position);
      return;
    }
    final session = _qualityClient?.active;
    if (session != null &&
        (position.inMilliseconds < session.startMs ||
            position.inMilliseconds >= session.endMs)) {
      await _switchQuality(_quality, position: position);
    } else {
      final local = position - Duration(milliseconds: _qualityOffsetMs);
      if (_seekTarget == null &&
          (_player.state.position - local).inMilliseconds.abs() < 30)
        return;
      final request = _seekRequest;
      final native = _player.platform;
      final cached =
          native is NativePlayer && playbackCacheContains(native, local);
      if (!mounted) return;
      setState(() {
        _seekTarget = position;
        _cachedSeek = cached;
      });
      try {
        // Let the demuxer retire its old connection after issuing seek. Closing
        // its current HTTP response first makes valid seeks look like I/O errors.
        if (!mounted ||
            request != _seekRequest ||
            generation != _mediaGeneration)
          return;
        if (native is NativePlayer) {
          await native
              .command([
                'seek',
                (local.inMilliseconds / 1000).toStringAsFixed(4),
                'absolute+exact',
              ])
              .timeout(const Duration(seconds: 15));
        } else {
          await _player.seek(local).timeout(const Duration(seconds: 15));
        }
        if (const bool.fromEnvironment('IMAGEFIND_PLAYBACK_DIAGNOSTICS'))
          debugPrint(
            'playback_seek_dispatched request=$request current=$_seekRequest target=$position position=${_player.state.position} buffering=${_player.state.buffering}',
          );
        if (mounted &&
            request == _seekRequest &&
            generation == _mediaGeneration &&
            native is NativePlayer) {
          _pausedSeekProbe?.cancel();
          _pausedSeekProbe = Timer.periodic(const Duration(milliseconds: 120), (
            _,
          ) async {
            if (!mounted ||
                request != _seekRequest ||
                generation != _mediaGeneration ||
                _seekTarget == null) {
              _pausedSeekProbe?.cancel();
              return;
            }
            if (_player.state.playing || _probingPausedSeek) return;
            _probingPausedSeek = true;
            try {
              // core-idle is true while paused and media_kit can expose that as
              // buffering. mpv's seeking/cache flags describe actual readiness.
              final seeking = await native
                  .getProperty('seeking')
                  .timeout(const Duration(seconds: 2));
              final caching = await native
                  .getProperty('paused-for-cache')
                  .timeout(const Duration(seconds: 2));
              if (mounted &&
                  request == _seekRequest &&
                  generation == _mediaGeneration &&
                  seeking == 'no' &&
                  caching == 'no')
                _finishSeek(decoderReady: true);
            } catch (_) {
              /* Position and buffering events remain the fallback. */
            } finally {
              _probingPausedSeek = false;
            }
          });
        }
        if (mounted &&
            generation == _mediaGeneration &&
            request == _seekRequest &&
            _seekTarget != null &&
            !_player.state.buffering &&
            (_player.state.position - local).inMilliseconds.abs() <= 1000) {
          _finishSeek();
        }
      } catch (_) {
        if (mounted &&
            request == _seekRequest &&
            generation == _mediaGeneration) {
          _seekDeadline?.cancel();
          setState(() {
            _seekTarget = null;
            _cachedSeek = false;
            _playbackError = '跳转失败，请重试';
          });
        }
      }
    }
  }

  Future<void> _switchQuality(
    String quality, {
    Duration? position,
    bool? resumePlaying,
  }) async {
    final client = _qualityClient;
    if (client == null || _offlinePlayback || !_engineReady) return;
    final ticket = client.cancelPending();
    setState(() {
      _qualityBusy = true;
      _qualityError = null;
      _qualityRetry = quality;
    });
    PlaybackQualitySession? prepared;
    try {
      var requested = position ?? _sourcePosition;
      if (quality != 'original') {
        var attempts = 0;
        while (client.current(ticket)) {
          if (++attempts > 3) throw const ApiException('转码速度暂时跟不上播放，请暂停后重试');
          prepared = await client.prepare(
            _videoId,
            quality,
            requested.inMilliseconds,
            ticket,
          );
          final latest = position ?? _sourcePosition;
          if (latest.inMilliseconds >= prepared.startMs &&
              (latest.inMilliseconds < prepared.endMs ||
                  latest.inMilliseconds == prepared.endMs &&
                      prepared.endMs >= prepared.durationMs)) {
            requested = latest;
            break;
          }
          await client.release(prepared.id);
          prepared = null;
          requested = latest;
        }
      }
      // Serialize native opens; an old open cannot finish after a newer choice.
      _qualityCommit = _qualityCommit.catchError((Object _) {}).then((_) async {
        if (!mounted || !client.current(ticket)) return;
        final saved = position ?? _sourcePosition;
        final playing = resumePlaying ?? _player.state.playing,
            rate = _player.state.rate;
        final oldMedia = _currentMedia,
            oldSession = client.active,
            oldOffset = _qualityOffsetMs;
        final oldQuality = _quality, oldRoute = _serverPlayback;
        final volume = _player.state.volume;
        try {
          _switchingRenderer = true;
          final ready = _player.stream.duration
              .firstWhere((duration) => duration > Duration.zero)
              .timeout(const Duration(seconds: 20));
          await Future.wait<dynamic>([
            ready,
            (() async {
              if (quality == 'original') {
                _qualityOffsetMs = 0;
                if (_preferredRoute == 'direct' &&
                    {'direct', 'encrypted'}.contains(_video?.sourceMode)) {
                  try {
                    await _openDirectPlayback(position: saved, play: playing);
                  } catch (_) {
                    await _openServerPlayback(position: saved, play: playing);
                  }
                } else {
                  await _openServerPlayback(position: saved, play: playing);
                }
              } else {
                final session = prepared!;
                final playlist = client.api.absoluteUri(
                  session.data['playlist_url']?.toString(),
                );
                if (!playlist.hasScheme) throw const ApiException('播放地址不可用');
                await _openMedia(
                  Media(
                    playlist.toString(),
                    httpHeaders: client.api.mediaHeaders,
                  ),
                  play: playing,
                );
                _qualityOffsetMs = session.startMs;
                await _player.seek(
                  saved - Duration(milliseconds: session.startMs),
                );
                _serverPlayback = true;
              }
            })(),
          ]);
          await _player.setRate(rate);
          await _player.setVolume(volume);
          if (!playing) await _player.pause();
          if (!mounted) return;
          if (!client.current(ticket)) throw PlaybackQualityCancelled();
          client.active = prepared;
          setState(() {
            _quality = quality;
            _playbackError = null;
          });
          if (oldSession != null && oldSession.id != prepared?.id)
            await client.release(oldSession.id);
          if (quality != 'original') {
            final previewClient = _previewClient;
            _previewClient = null;
            if (previewClient != null) await previewClient.close();
            await _directSession?.close();
            _directSession = null;
          }
        } catch (_) {
          _qualityOffsetMs = oldOffset;
          _serverPlayback = oldRoute;
          _quality = oldQuality;
          if (oldMedia != null && mounted) {
            await _openMedia(oldMedia, play: playing);
            await _player.seek(saved - Duration(milliseconds: oldOffset));
            await _player.setRate(rate);
            await _player.setVolume(volume);
            if (!playing) await _player.pause();
          }
          rethrow;
        } finally {
          _switchingRenderer = false;
        }
      });
      await _qualityCommit;
    } on PlaybackQualityCancelled {
      // A newer choice or disposal owns the player now.
    } catch (error) {
      if (mounted && client.current(ticket))
        setState(() => _qualityError = '$error');
      if (prepared != null && prepared.id != client.active?.id)
        await client.release(prepared.id);
    } finally {
      if (mounted && client.current(ticket))
        setState(() => _qualityBusy = false);
    }
  }

  Future<void> _switchRoute(String value) async {
    if (_loading || _offlinePlayback) return;
    if (_quality != 'original' || _qualityBusy) {
      _qualityClient?.cancelPending();
      _preferredRoute = value;
      await ref.read(secureStorageProvider).write(key: _routeKey, value: value);
      await _switchQuality('original');
      return;
    }
    _qualityClient?.cancelPending();
    _qualityBusy = false;
    final position = _sourcePosition;
    final playing = _player.state.playing;
    final rate = _player.state.rate;
    setState(() {
      _loading = true;
      _preferredRoute = value;
    });
    try {
      await ref.read(secureStorageProvider).write(key: _routeKey, value: value);
      if (!mounted) return;
      _directRetryAttempted = false;
      if (value == 'direct' &&
          {'direct', 'encrypted'}.contains(_video?.sourceMode)) {
        try {
          await _openDirectPlayback(position: position);
          if (_playbackError != null) throw ApiException(_playbackError!);
        } catch (error) {
          if (!mounted) return;
          await _openServerPlayback(position: position);
        }
      } else {
        await _openServerPlayback(position: position);
      }
      if (!mounted) return;
      await _player.setRate(rate);
      if (!playing) await _player.pause();
    } catch (error) {
      if (mounted) setState(() => _playbackError = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleFullscreen() => _orientationChange = _orientationChange
      .catchError((_) {})
      .then((_) async {
        if (mounted) await _setFullscreen(!_fullscreen);
      });

  Future<void> _setFullscreen(bool next) async {
    setState(() => _fullscreen = next);
    await SystemChrome.setEnabledSystemUIMode(
      next ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    await _orientFullscreen();
  }

  /// Starts the native media engine (lazily, off the app startup path) and only
  /// then creates the [Player].
  ///
  /// Creating a `Player` before the engine is up throws or hangs inside
  /// `package:media_kit`; doing it here keeps that risk out of `main()`.
  void _watchDirectRead() {
    _readDeadline?.cancel();
    if (!_engineReady ||
        _waitingForMedia ||
        (!_player.state.playing && _seekTarget == null) ||
        !_player.state.buffering)
      return;
    final generation = _mediaGeneration;
    _readDeadline = Timer(const Duration(seconds: 15), () {
      if (!mounted ||
          generation != _mediaGeneration ||
          !_player.state.buffering ||
          (!_player.state.playing && _seekTarget == null))
        return;
      setState(
        () => _playbackError = _offlinePlayback
            ? '本机文件长时间未响应，请重试或切换兼容解码'
            : '媒体长时间未响应，请重试或切换播放方式',
      );
    });
  }

  void _listenPlayer() {
    unawaited(_bufferingUpdates?.cancel());
    _bufferingUpdates = _player.stream.buffering.distinct().listen((_) {
      if (mounted && _engineReady) {
        _finishSeek();
        if (_player.state.buffering)
          _preparation.cancel();
        else
          _schedulePreparation();
      }
      _watchDirectRead();
    });
    unawaited(_positionUpdates?.cancel());
    _positionUpdates = _player.stream.position.listen((position) {
      if (!mounted ||
          _mediaReadyAt == null ||
          _switchingRenderer ||
          _qualityBusy)
        return;
      final source = position + Duration(milliseconds: _qualityOffsetMs);
      if (_seekTarget != null) {
        _finishSeek();
      } else if (source > Duration.zero) {
        _stablePosition = source;
      }
    });
    _transferPlayback?.cancel();
    _transferPlayback = _player.stream.playing.distinct().listen((playing) {
      _watchDirectRead();
      if (mounted && !playing && _seekTarget == null && _mediaReadyAt != null)
        unawaited(_saveProgress());
      if (mounted)
        unawaited(
          AndroidTransferHost.instance.reportPlayback(
            identityHashCode(this),
            playing,
          ),
        );
    });
    _videoDimensions?.cancel();
    _videoDimensions = _player.stream.videoParams.listen((params) {
      final width = params.dw ?? 0, height = params.dh ?? 0;
      if (!mounted || width <= 0 || height <= 0) return;
      // media_kit rotates its texture using this same metadata. Apply it only
      // to the layout ratio, never a second time to the decoded picture.
      final rotated = (params.rotate ?? 0) % 180 != 0;
      final aspect = rotated ? height / width : width / height;
      if (_decodedAspect == aspect) return;
      setState(() => _decodedAspect = aspect);
      if (_fullscreen) unawaited(_orientFullscreen());
    });
    _qualityCompleted?.cancel();
    _qualityCompleted = _player.stream.completed.listen((completed) {
      final session = _qualityClient?.active;
      final endMs = session == null
          ? 0
          : (_sourcePosition.inMilliseconds > session.endMs
                ? _sourcePosition.inMilliseconds
                : session.endMs);
      if (completed &&
          session != null &&
          session.durationMs > 0 &&
          endMs < session.durationMs - 500 &&
          !_qualityBusy) {
        unawaited(
          _switchQuality(
            _quality,
            position: Duration(milliseconds: endMs),
            resumePlaying: true,
          ),
        );
      } else if (completed) {
        unawaited(
          _saveProgress(completed: true).then((_) {
            if (mounted &&
                !_changingEpisode &&
                ref.read(playbackPreferencesProvider)['autoplay'] == true)
              _episode(1);
          }),
        );
      }
    });
    unawaited(_errorSubscription?.cancel());
    unawaited(_outputErrors?.cancel());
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
    final wasPlaying = _player.state.playing;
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
      _bufferConfigured = false;
      _readiness?.dispose();
      _player = Player(
        configuration: const PlayerConfiguration(bufferSize: 24 * 1024 * 1024),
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
      await _openMedia(media.copyWith(start: saved), play: wasPlaying);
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
      configuration: const PlayerConfiguration(bufferSize: 24 * 1024 * 1024),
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

  Future<void> _openDirectPlayback({
    Duration? position,
    bool play = true,
  }) async {
    final previewClient = _previewClient;
    _previewClient = null;
    if (previewClient != null) await previewClient.close();
    _qualityOffsetMs = 0;
    final api = ref.read(apiProvider);
    if (!await _allowInsecureEncryptedAccess(
      _video?.sourceMode == 'encrypted',
    )) {
      throw const ApiException('已取消不安全的加密直连。');
    }
    final mediaId = _videoId;
    final prepared = _preparation.take(mediaId, api.serverRoot!, false);
    final manifest =
        prepared?.manifest ??
        await api.createDirectAccess(mediaId, purpose: 'playback');
    await _cachedStream?.close();
    _cachedStream = null;
    _directUrl = manifest.url;
    await _directSession?.close();
    _directSession = null;
    Media media;
    if (manifest.encrypted) {
      late final DirectPlaybackSession session;
      try {
        session = await DirectPlaybackSession.start(
          manifest: manifest,
          cacheDirectory: prepared?.directory.path,
          cacheLimit: prepared?.limit ?? 32 * 1024 * 1024,
          refresh: () async {
            final next = await api.createDirectAccess(
              mediaId,
              purpose: 'playback',
            );
            _directUrl = next.url;
            return next;
          },
        );
      } on DirectMediaException catch (error) {
        throw ApiException(error.message, statusCode: error.statusCode);
      }
      _directSession = session;
      media = Media(session.uri.toString());
    } else {
      if (prepared == null) {
        media = Media(manifest.url, httpHeaders: manifest.headers);
      } else {
        final reader = DirectCloudReader(
          manifest,
          () => api.createDirectAccess(mediaId, purpose: 'playback'),
          playback: true,
          cache: prepared.cache,
        );
        _cachedStream = await CachedPlaybackStream.start(
          size: manifest.ciphertextSize,
          contentType: manifest.contentType,
          read: (a, b) => reader.read(a, b),
          closeReader: reader.close,
        );
        media = Media(_cachedStream!.uri.toString());
      }
    }
    if (!mounted) {
      await _directSession?.close();
      return;
    }
    setState(() => _playbackError = null);
    _serverPlayback = false;
    await _openMedia(media.copyWith(start: position), play: play);
  }

  Future<void> _openServerPlayback({
    Duration? position,
    bool play = true,
  }) async {
    final previewClient = _previewClient;
    _previewClient = null;
    if (previewClient != null) await previewClient.close();
    _qualityOffsetMs = 0;
    final api = ref.read(apiProvider);
    final prepared = _preparation.take(_videoId, api.serverRoot!, true);
    await _cachedStream?.close();
    _cachedStream = null;
    if (prepared != null) {
      final video = _video!;
      final reader = DirectCloudReader(
        prepared.manifest,
        () => PlaybackPreparation.manifest(api, video, true),
        playback: true,
        cache: prepared.cache,
      );
      _cachedStream = await CachedPlaybackStream.start(
        size: prepared.manifest.ciphertextSize,
        contentType: prepared.manifest.contentType,
        read: (a, b) => reader.read(a, b),
        closeReader: reader.close,
      );
    }
    await _directSession?.close();
    _directSession = null;
    if (!mounted) return;
    setState(() => _playbackError = null);
    _serverPlayback = true;
    await _openMedia(
      Media(
        _cachedStream?.uri.toString() ??
            api.streamUri(_video!, proxy: true).toString(),
        httpHeaders: api.mediaHeaders,
        start: position,
      ),
      play: play,
    );
  }

  Future<void> _openMedia(Media media, {bool play = true}) async {
    _currentMedia = media;
    _seekRequest++;
    _seekCoordinator?.close();
    _seekDeadline?.cancel();
    _pausedSeekProbe?.cancel();
    _readDeadline?.cancel();
    _seekTarget = null;
    _cachedSeek = false;
    _waitingForMedia = true;
    final generation = ++_mediaGeneration;
    _seekCoordinator = LatestSeekCoordinator((position) async {
      if (mounted && generation == _mediaGeneration)
        await _applySeekSource(position);
    });
    _readiness?.dispose();
    _firstFrameTimer?.cancel();
    _decodeSampleTimer?.cancel();
    _decoder = null;
    _decoderDroppedFrames = null;
    _mediaOpenedAt = DateTime.now();
    _mediaReadyAt = null;
    if (!_bufferConfigured && _player.platform is NativePlayer) {
      final native = _player.platform as NativePlayer;
      // media_kit otherwise enables disk cache. Keep this bounded memory buffer
      // independent of device storage throughput and whole-file download size.
      for (final entry in {
        'cache-on-disk': 'no',
        'demuxer-max-back-bytes': '16777216',
        'demuxer-seekable-cache': 'yes',
        'cache-pause-wait': '1',
      }.entries) {
        await native
            .setProperty(entry.key, entry.value)
            .timeout(const Duration(seconds: 10));
      }
      _bufferConfigured = true;
    }
    if (!mounted || generation != _mediaGeneration) return;
    _readiness = PlaybackReadiness(
      positions: _player.stream.position,
      durations: _player.stream.duration,
      firstFrame: _controller.waitUntilFirstFrameRendered,
      start: media.start ?? Duration.zero,
      deadline: Duration(
        seconds: !_serverPlayback && !_offlinePlayback ? 15 : 18,
      ),
      play: play,
      onReady: () {
        if (mounted && generation == _mediaGeneration) {
          _schedulePreparation();
          _mediaReadyAt = DateTime.now();
          debugPrint(
            'playback_first_frame ms=${_mediaReadyAt!.difference(_mediaOpenedAt!).inMilliseconds}',
          );
          _waitingForMedia = false;
          if (_sourcePosition > Duration.zero)
            _stablePosition = _sourcePosition;
          setState(() {
            _loading = false;
            if (_playbackError == '视频尚未显示画面，可重试或切换兼容解码') _playbackError = null;
          });
          if (Platform.isAndroid && play) {
            _decodeSampleTimer = Timer(const Duration(seconds: 8), () {
              unawaited(_sampleDecoder(generation));
            });
          }
        }
      },
      onTimeout: () {
        if (mounted &&
            generation == _mediaGeneration &&
            _offlinePlayback &&
            !_offlineCompatibilityTried) {
          _offlineCompatibilityTried = true;
          unawaited(
            _switchRenderer(
              surface: false,
              software: true,
              position: media.start ?? Duration.zero,
            ).catchError((Object e) {
              if (mounted)
                setState(() => _playbackError = '本机视频解码失败，可重试或用其他应用打开');
            }),
          );
          return;
        }
        if (mounted && generation == _mediaGeneration)
          setState(() {
            _loading = false;
            _playbackError = '视频尚未显示画面，可重试或切换兼容解码';
          });
      },
    );
    await _player
        .open(media, play: play)
        .timeout(
          const Duration(seconds: 25),
          onTimeout: () {
            if (generation == _mediaGeneration && _mediaReadyAt != null) return;
            throw const ApiException('播放器打开超时，请重试或切换播放方式');
          },
        );
  }

  Future<void> _sampleDecoder(int generation) async {
    final native = _player.platform;
    if (!mounted || generation != _mediaGeneration || native is! NativePlayer) {
      return;
    }
    try {
      final decoder = await native.getProperty('hwdec-current');
      final dropped = int.tryParse(
        await native.getProperty('decoder-frame-drop-count'),
      );
      if (!mounted || generation != _mediaGeneration) return;
      _decoder = decoder;
      _decoderDroppedFrames = dropped;
      if (!_qualityHintShown &&
          _quality == 'original' &&
          !_offlinePlayback &&
          !_qualityBusy &&
          _player.state.playing &&
          _qualities.contains('720p') &&
          (decoder == 'no' || (dropped ?? 0) >= 15)) {
        _qualityHintShown = true;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: const Text('原画解码负载较高，可切换 720p'),
            persist: false,
            duration: const Duration(seconds: 5),
            showCloseIcon: true,
            action: SnackBarAction(
              label: '切换 720p',
              onPressed: () => unawaited(_switchQuality('720p')),
            ),
          ),
        );
      }
    } on Exception {
      // Some renderers do not expose decoder properties.
    }
  }

  Future<void> _openHlsFallback({Duration? position}) async {
    final api = ref.read(apiProvider);
    await _directSession?.close();
    _directSession = null;
    if (!mounted) return;
    _serverPlayback = true;
    try {
      final client = _previewClient ??= PlaybackQualityClient(api);
      final ticket = client.cancelPending();
      final requested = position ?? _sourcePosition;
      final session = await client.prepare(
        _videoId,
        'compatible',
        requested.inMilliseconds,
        ticket,
      );
      if (!mounted || !client.current(ticket)) {
        await client.release(session.id);
        return;
      }
      final old = client.active;
      client.active = session;
      if (old != null) await client.release(old.id);
      _qualityOffsetMs = session.startMs;
      final playlist = api.absoluteUri(
        session.data['playlist_url']?.toString(),
      );
      if (playlist.hasScheme) {
        await _openMedia(
          Media(playlist.toString(), httpHeaders: api.mediaHeaders),
        );
        if (mounted && client.current(ticket))
          await _player.seek(
            requested - Duration(milliseconds: session.startMs),
          );
      }
    } on PlaybackQualityCancelled {
      return;
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    }
  }

  Future<void> _handlePlaybackError(String message) async {
    if (_switchingRenderer ||
        _seekTarget != null ||
        _changingEpisode ||
        !mounted)
      return;
    if (_qualityClient?.active != null) {
      setState(() {
        _qualityError = '画质播放中断，请重试';
        _qualityRetry = _quality;
      });
      return;
    }
    if (_loading) {
      setState(() => _playbackError = message);
      return;
    }
    if (mounted)
      setState(() {
        _playbackError = message;
        _loading = false;
      });
    if (_seekTarget != null || _changingEpisode) return;
    if (_handlingPlaybackError || !mounted) return;
    _handlingPlaybackError = true;
    final position = _sourcePosition;
    try {
      if (!_offlinePlayback && !_serverPlayback && !_directRetryAttempted) {
        _directRetryAttempted = true;
        try {
          await _openDirectPlayback(position: position);
          if (_playbackError != null) throw ApiException(_playbackError!);
          return;
        } catch (_) {}
      }
      if (!_serverPlayback && !_offlinePlayback) {
        if (!mounted) return;
        try {
          await _openServerPlayback(position: position);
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
        scrollable: true,
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        title: const Text('播放方式'),
        content: Text(
          _playbackError ??
              (_offlinePlayback ? '可重试本机文件，或切换兼容解码。' : '可重试当前视频，或选择服务器兼容预览。'),
        ),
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
          if (!_offlinePlayback)
            TextButton(
              onPressed: () => Navigator.pop(context, 'hls'),
              child: const Text('服务器兼容预览'),
            ),
          if (!_offlinePlayback)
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
        if (_offlinePlayback && _currentMedia != null) {
          await _openMedia(
            _currentMedia!.copyWith(
              start: position ?? _stablePosition ?? Duration.zero,
            ),
          );
        } else if (_preferredRoute == 'direct' &&
            {'direct', 'encrypted'}.contains(_video?.sourceMode)) {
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

  ImageFindApi? _progressApi;

  Future<void> _saveProgress({bool completed = false}) async {
    if (_video == null || !_engineReady || _switchingRenderer) return;
    if (_stablePosition == null && !completed) return;
    final position = (_stablePosition ?? _sourcePosition).inMilliseconds;
    final end = _qualityClient?.active?.durationMs ?? _video!.durationMs;
    final finished =
        completed ||
        (_player.state.completed && end > 0 && position >= end - 500);
    // Capture dependencies before awaiting, including when called by dispose.
    final api = _progressApi;
    if (api == null) return;
    try {
      if (_progressKey != null) {
        await _progressPreferences?.setInt(
          _progressKey!,
          finished ? 0 : position,
        );
      }
    } catch (_) {}
    try {
      if (_offlinePlayback &&
          api.offlineNamespace != null &&
          api.offlineCatalog != null) {
        await api.offlineCatalog!.queueProgress(
          api.offlineNamespace!,
          _videoId,
          position,
          finished,
        );
      } else if (!_offlinePlayback) {
        await api.rememberPlayback(_videoId, position, finished);
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground &&
        ref.read(playbackPreferencesProvider)['background'] != true)
      _preparation.cancel();
    if (_foreground) _schedulePreparation();
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached)
      _saveProgress();
  }

  @override
  void dispose() {
    _prepareTimer?.cancel();
    _preparation.close();
    unawaited(_preparationTransfers?.cancel());
    unawaited(_cachedStream?.close());
    unawaited(_transferPlayback?.cancel());
    unawaited(
      AndroidTransferHost.instance.reportPlayback(
        identityHashCode(this),
        false,
      ),
    );
    _seekCoordinator?.close();
    WidgetsBinding.instance.removeObserver(this);
    if (_fullscreen) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(
        SystemChrome.setPreferredOrientations(DeviceOrientation.values),
      );
    }
    _progressTimer?.cancel();
    _qualityCompleted?.cancel();
    final previewClient = _previewClient;
    if (previewClient != null) unawaited(previewClient.close());
    final qualityClient = _qualityClient;
    if (qualityClient != null) unawaited(qualityClient.close());
    _firstFrameTimer?.cancel();
    _decodeSampleTimer?.cancel();
    _seekDeadline?.cancel();
    _pausedSeekProbe?.cancel();
    _readDeadline?.cancel();
    unawaited(_bufferingUpdates?.cancel());
    unawaited(_positionUpdates?.cancel());
    _readiness?.dispose();
    _mediaGeneration++;
    _errorSubscription?.cancel();
    _outputErrors?.cancel();
    _videoDimensions?.cancel();
    _saveProgress();
    final directSession = _directSession;
    if (directSession != null) unawaited(directSession.close());
    if (_engineReady) _player.dispose();
    super.dispose();
  }

  Map<String, String> _playbackInformation() {
    final video = _video ?? widget.initialVideo;
    final state = _player.state;
    final bitrate = video?.videoBitrate ?? 0;
    final container = video?.containerBitrate ?? 0;
    final estimated = video != null && video.durationMs > 0
        ? (video.sizeBytes * 8000 / video.durationMs).round()
        : 0;
    final route = _offlinePlayback
        ? '离线'
        : _quality != 'original' || _previewClient?.active != null
        ? '转码（中转）'
        : _serverPlayback
        ? '中转'
        : '直链';
    final url = _currentMedia?.uri;
    return {
      '标题': video?.title ?? '视频',
      '原视频分辨率': video != null && video.width > 0 && video.height > 0
          ? '${video.width} × ${video.height}'
          : '未知',
      '当前播放分辨率': (state.width ?? 0) > 0 && (state.height ?? 0) > 0
          ? '${state.width} × ${state.height}'
          : '待播放器读取',
      '时长': formatDuration(video?.durationMs ?? 0),
      '打开至首帧': _mediaOpenedAt != null && _mediaReadyAt != null
          ? '${_mediaReadyAt!.difference(_mediaOpenedAt!).inMilliseconds} ms'
          : '等待首帧与播放进度',
      '播放器缓存': '24 MiB 前读，16 MiB 回看',
      '编码': video?.codec.isNotEmpty == true ? video!.codec : '未知',
      if (_decoder?.isNotEmpty == true)
        '硬件解码': _decoder == 'no' ? '未启用' : _decoder!,
      if (_decoderDroppedFrames != null) '采样时解码丢帧': '$_decoderDroppedFrames',
      '原视频码率': bitrate > 0
          ? formatBitrate(bitrate)
          : container > 0
          ? '${formatBitrate(container)}（文件总码率）'
          : estimated > 0
          ? '${formatBitrate(estimated)}（文件平均码率估算）'
          : '未知',
      '画质': _quality == 'original' ? '原画' : _quality,
      '播放方式': route,
      if (_quality != 'original')
        '目标码率': formatBitrate(
          {'1080p': 5000000, '720p': 2500000, '480p': 1000000}[_quality] ?? 0,
        ),
      '直链地址': !_serverPlayback && !_offlinePlayback && _quality == 'original'
          ? _directUrl ?? '当前会话没有云盘直链'
          : '当前未使用直链',
      if (url != null && !_offlinePlayback)
        '当前播放地址': _directSession != null ? _directUrl ?? '正在获取云盘地址' : url,
      if (url != null && _directSession != null) '本机解密地址': url,
    };
  }

  @override
  Widget build(BuildContext context) {
    final video =
        _video ??
        widget.initialVideo ??
        VideoRecord(id: _videoId, title: '视频详情', durationMs: 0);
    final player = _engineReady
        ? PlayerSurface(
            key: _surfaceKey,
            title: video.title,
            information: _playbackInformation,
            qualityLabel: _quality == 'original'
                ? '原画'
                : _quality.toUpperCase(),
            qualityOptions: _offlinePlayback ? ['original'] : _qualities,
            onQuality: _offlinePlayback
                ? null
                : (value) => unawaited(_switchQuality(value)),
            qualityBusy: _qualityBusy,
            qualityError: _qualityError,
            onQualityRetry: () => unawaited(_switchQuality(_qualityRetry)),
            positionOffsetMs: _qualityOffsetMs,
            pendingSeek: _seekTarget,
            onQueue: () => unawaited(_showQueue()),
            onOrientation: () => unawaited(_toggleOrientation()),
            onSeek: _seekSource,
            onQuickMarker:
                !_offlinePlayback &&
                    _engineReady &&
                    !_waitingForMedia &&
                    _seekTarget == null
                ? () => unawaited(_addMarker())
                : null,
            markerSaving: _markerSaving,
            waitingForMedia: _waitingForMedia,
            seeking: _seekTarget != null,
            cachedSeek: _cachedSeek,
            routeLabel: _offlinePlayback
                ? '离线'
                : _quality != 'original'
                ? '转码'
                : _serverPlayback
                ? '中转'
                : '直连',
            preferredRoute: _preferredRoute,
            onRoute: _offlinePlayback
                ? null
                : (value) => unawaited(_switchRoute(value)),
            collectionPlayback: _episodes.length > 1,
            onPrevious: _episodes.indexWhere((v) => v.id == _videoId) > 0
                ? () => _episode(-1)
                : null,
            onNext:
                _episodes.indexWhere((v) => v.id == _videoId) >= 0 &&
                    _episodes.indexWhere((v) => v.id == _videoId) <
                        _episodes.length - 1
                ? () => _episode(1)
                : null,
            mediaId: _videoId,
            rotationTurns: _quarterTurns,
            onRotation: (turns) {
              setState(() => _quarterTurns = turns);
              if (_fullscreen) unawaited(_orientFullscreen());
            },
            fullscreen: _fullscreen,
            error: _playbackError,
            onFullscreen: () => unawaited(_toggleFullscreen()),
            onRecovery: () =>
                unawaited(_offerPlaybackFallback(position: _sourcePosition)),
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
    final detailPane = _DetailPane(
      key: ValueKey(_videoId),
      offline: _offlinePlayback,
      video: video,
      player: _engineReady ? _player : null,
      onSeek: _seekSource,
      tab: _tab,
      favorited: _favorited,
      onTab: (value) => setState(() => _tab = value),
      onFavorite: _toggleFavorite,
      onMarker: _addMarker,
      markerRevision: _markerRevision,
      onOffline: _downloadOffline,
      onMore: _more,
      onEdit: _edit,
    );
    final detail = Column(
      children: [
        if (_episodeError != null)
          TextButton(
            onPressed: _loadEpisodes,
            child: const Text('合集目录加载失败，点击重试'),
          ),
        detailPane,
      ],
    );
    final backScope = AppBackScope.maybeOf(context);
    backScope?.beforeBack = () async {
      if (!_fullscreen) return false;
      await _toggleFullscreen();
      return true;
    };
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen && backScope == null)
          unawaited(_toggleFullscreen());
      },
      child: Scaffold(
        backgroundColor: _fullscreen
            ? Colors.black
            : Theme.of(context).scaffoldBackgroundColor,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 840;
              final width = _fullscreen || !wide
                  ? constraints.maxWidth
                  : constraints.maxWidth * 6 / 11;
              final height = _fullscreen
                  ? constraints.maxHeight
                  : (width / _displayAspect).clamp(
                      0.0,
                      wide ? constraints.maxHeight : constraints.maxHeight * .6,
                    );
              // Stable parentage keeps the native video output attached.
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 0,
                    top: !_fullscreen && wide
                        ? (constraints.maxHeight - height) / 2
                        : 0,
                    width: width,
                    height: height,
                    child: player,
                  ),
                  if (!_fullscreen)
                    Positioned(
                      left: wide ? width : 0,
                      top: wide ? 0 : height,
                      width: wide
                          ? constraints.maxWidth - width
                          : constraints.maxWidth,
                      height: wide
                          ? constraints.maxHeight
                          : (constraints.maxHeight - height).clamp(
                              0.0,
                              double.infinity,
                            ),
                      child: SingleChildScrollView(child: detail),
                    ),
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
      await ref.read(apiProvider).updateVideoState(_videoId, {
        'favorited': next,
      });
      if (mounted) showMessage(context, next ? '已收藏' : '已取消收藏');
    } on ApiException catch (error) {
      if (mounted) {
        setState(() => _favorited = !next);
        showMessage(context, error.message, error: true);
      }
    }
  }

  bool _markerSaving = false;
  int _markerRevision = 0;
  Future<void> _addMarker() async {
    if (!_engineReady ||
        _markerSaving ||
        _seekTarget != null ||
        _waitingForMedia)
      return;
    final positionMs = _sourcePosition.inMilliseconds;
    setState(() => _markerSaving = true);
    try {
      await ref.read(apiProvider).addMarker(_videoId, positionMs);
      if (mounted) {
        setState(() => _markerRevision++);
        showMessage(context, '已记住 ${formatDuration(positionMs)}');
      }
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    } finally {
      if (mounted) setState(() => _markerSaving = false);
    }
  }

  Future<void> _refreshVideo({bool coverSaved = false}) async {
    refreshVideoSurfaces(ref);
    try {
      final video = await ref.read(apiProvider).video(_videoId, force: true);
      if (mounted)
        setState(() {
          _video = video;
          _favorited = video.favorited;
        });
    } catch (error) {
      if (mounted)
        showMessage(
          context,
          '${coverSaved ? '封面已保存，刷新失败' : '无法刷新资料'}：$error',
          error: true,
        );
    }
  }

  Future<void> _edit(String? field) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => VideoEditorScreen(videoId: _videoId, field: field),
      ),
    );
    if (changed == true && mounted) await _refreshVideo();
  }

  Future<void> _more() async {
    final masked = ref.read(maskCoversProvider).valueOrNull ?? false;
    final action = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * .8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(12),
          children: [
            for (final item in <(String, String, IconData)>[
              ('collection', '加入合集', Icons.collections_bookmark_outlined),
              (
                'mask',
                masked ? '关闭封面遮罩' : '开启封面遮罩',
                Icons.visibility_off_outlined,
              ),
              ('cover', '设置封面', Icons.image_outlined),
              ('edit', '编辑资料', Icons.edit_outlined),
              ('delete', '删除视频', Icons.delete_outline_rounded),
            ])
              ListTile(
                leading: Icon(item.$3),
                title: Text(item.$2),
                onTap: () => Navigator.pop(sheetContext, item.$1),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    try {
      switch (action) {
        case 'collection':
          final changed = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => VideoCollectionScreen(videoId: _videoId),
            ),
          );
          if (changed == true && mounted) await _refreshVideo();
          break;
        case 'mask':
          final currentMask = await ref.read(maskCoversProvider.future);
          await ref.read(apiProvider).updatePreferences({
            'mask_covers': !currentMask,
          });
          ref.invalidate(maskCoversProvider);
          if (mounted)
            showMessage(context, currentMask ? '封面遮罩已关闭' : '封面遮罩已开启');
          break;
        case 'edit':
          await _edit(null);
          break;
        case 'cover':
          if (_engineReady) {
            try {
              await _player.pause().timeout(const Duration(seconds: 1));
            } catch (_) {
              // Decoder failures must not prevent cover editing.
            }
          }
          if (!mounted) return;
          final coverSaved = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => VideoCoverScreen(
                videoId: _videoId,
                timestampMs: _engineReady ? _sourcePosition.inMilliseconds : 0,
              ),
            ),
          );
          if (mounted) await _refreshVideo(coverSaved: coverSaved == true);
          break;
        case 'delete':
          final deleted = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => DeleteVideoDialog(
              videoId: _videoId,
              title: _video?.title ?? '此视频',
            ),
          );
          if (deleted == true && mounted) {
            _video =
                null; // Prevent disposal from recreating playback state for a deleted record.
            refreshVideoSurfaces(ref);
            if (_engineReady) await _player.pause();
            if (mounted) Navigator.of(context).pop();
          }
          break;
      }
    } catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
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
    super.key,
    this.offline = false,
    required this.video,
    required this.player,
    required this.onSeek,
    required this.tab,
    required this.favorited,
    required this.onTab,
    required this.onFavorite,
    required this.onMarker,
    this.markerRevision = 0,
    required this.onOffline,
    required this.onMore,
    required this.onEdit,
  });
  final VideoRecord video;
  final Player? player;
  final Future<void> Function(Duration) onSeek;
  final bool offline;
  final int tab;
  final int markerRevision;
  final bool favorited;
  final ValueChanged<int> onTab;
  final VoidCallback onFavorite;
  final VoidCallback onMarker;
  final VoidCallback onOffline;
  final VoidCallback onMore;
  final ValueChanged<String?> onEdit;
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
        if (!offline)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _PlayerAction(
                icon: favorited
                    ? Icons.star_rounded
                    : Icons.star_outline_rounded,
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
                onTap: onMore,
              ),
            ],
          ),
        const SizedBox(height: 12),
        if (!offline)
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
        if (!offline && tab == 0 && player != null)
          _MarkersTab(
            key: ValueKey((video.id, markerRevision)),
            videoId: video.id,
            player: player!,
            onSeek: onSeek,
          ),
        if (!offline && tab == 0 && player == null) const Text('播放器就绪后可查看收藏时刻'),
        if (offline || tab == 1)
          _InfoTab(video: video, onEdit: offline ? null : onEdit),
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
      Flexible(
        child: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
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
  const _MarkersTab({
    super.key,
    required this.videoId,
    required this.player,
    required this.onSeek,
  });
  final String videoId;
  final Player player;
  final Future<void> Function(Duration) onSeek;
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
                    widget.onSeek(Duration(milliseconds: item.positionMs)),
              ),
            )
            .toList(),
      );
    },
  );
}

class _InfoTab extends StatelessWidget {
  const _InfoTab({required this.video, required this.onEdit});
  final VideoRecord video;
  final ValueChanged<String?>? onEdit;
  @override
  Widget build(BuildContext context) => GroupSurface(
    children: [
      AppListTile(
        icon: Icons.title_rounded,
        title: '标题',
        subtitle: video.title,
        onTap: onEdit == null ? null : () => onEdit!('title'),
      ),
      AppListTile(
        icon: Icons.collections_bookmark_outlined,
        title: '系列',
        subtitle: video.collectionNames.isNotEmpty
            ? video.collectionNames.join(' · ')
            : video.series.isEmpty
            ? '未整理'
            : video.series,
        onTap: onEdit == null ? null : () => onEdit!('series'),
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
        onTap: onEdit == null ? null : () => onEdit!('tags'),
      ),
    ],
  );
}
