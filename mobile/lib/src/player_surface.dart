import 'playback_buffer.dart';
import 'overlay_sheet.dart';
import 'dart:async';
import 'update_coalescing.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'models.dart';
import 'playback_information.dart';

Duration boundedSeek(Duration position, Duration delta, Duration duration) =>
    Duration(
      milliseconds: (position.inMilliseconds + delta.inMilliseconds).clamp(
        0,
        duration.inMilliseconds > 0 ? duration.inMilliseconds : 1 << 53,
      ),
    );

/// A single video surface survives layout and fullscreen transitions.
class PlayerSurface extends StatefulWidget {
  const PlayerSurface({
    super.key,
    required this.player,
    required this.controller,
    required this.title,
    required this.loading,
    required this.fullscreen,
    required this.onFullscreen,
    required this.onBack,
    required this.onRecovery,
    this.information,
    this.mediaId,
    this.onRotation,
    this.rotationTurns = 0,
    this.knownDurationMs = 0,
    this.positionOffsetMs = 0,
    this.onSeek,
    this.qualityLabel = '原画',
    this.qualityOptions = const ['original'],
    this.onQuality,
    this.qualityBusy = false,
    this.qualityError,
    this.onQualityRetry,
    this.error,
    this.frameBuilder,
    this.routeLabel = '中转',
    this.preferredRoute = 'direct',
    this.onRoute,
    this.collectionPlayback = false,
    this.onPrevious,
    this.onNext,
  });
  final Map<String, String> Function()? information;
  final String? mediaId;
  final ValueChanged<int>? onRotation;
  final int rotationTurns;
  final String qualityLabel;
  final List<String> qualityOptions;
  final ValueChanged<String>? onQuality;
  final bool qualityBusy;
  final String? qualityError;
  final VoidCallback? onQualityRetry;
  final int positionOffsetMs;
  final Future<void> Function(Duration)? onSeek;
  final String routeLabel, preferredRoute;
  final ValueChanged<String>? onRoute;
  final bool collectionPlayback;
  final VoidCallback? onPrevious, onNext;
  final Player player;
  final VideoController controller;
  final String title;
  final bool loading, fullscreen;
  final int knownDurationMs;
  final String? error;
  final Widget Function(BoxFit fit)? frameBuilder;
  final VoidCallback onFullscreen, onBack, onRecovery;
  @override
  State<PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<PlayerSurface> {
  late Stream<Duration> _positions;
  void _bindPositions() {
    _positions = sampleLatest(
      widget.player.stream.position,
      const Duration(milliseconds: 250),
    );
  }

  @override
  void didUpdateWidget(covariant PlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      _bindPositions();
      _listenBuffering();
    }
    if (oldWidget.mediaId != widget.mediaId ||
        (widget.mediaId == null && oldWidget.title != widget.title)) {
      _informationOpen = false;
      _locked = false;
      _quarterTurns = 0;
      _fit = BoxFit.contain;
      _adjustPicture = false;
      _zoom = 1;
      _panX = _panY = 0;
    }
  }

  StreamSubscription<bool>? _bufferingSubscription;
  void _listenBuffering() {
    _bufferingSubscription?.cancel();
    _bufferingSubscription = widget.player.stream.buffering.listen((_) {
      if (mounted) setState(() {});
    });
  }

  Timer? _hide;
  bool _visible = true;
  bool _locked = false;
  bool _informationOpen = false;
  bool _boost = false;
  double _restoreRate = 1;
  double? _scrubbing;
  int _quarterTurns = 0;
  BoxFit _fit = BoxFit.contain;
  bool _adjustPicture = false;
  double _zoom = 1, _panX = 0, _panY = 0;
  String? _hint;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _listenBuffering();
    _quarterTurns = widget.rotationTurns;
    _bindPositions();
    _armHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    _bufferingSubscription?.cancel();
    _hintTimer?.cancel();
    if (_boost) unawaited(widget.player.setRate(_restoreRate));
    super.dispose();
  }

  void _armHide() {
    _hide?.cancel();
    if (_boost || _scrubbing != null || _informationOpen) return;
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && widget.player.state.playing)
        setState(() => _visible = false);
    });
  }

  void _flash(String message) {
    _hintTimer?.cancel();
    setState(() => _hint = message);
    _hintTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _hint = null);
    });
  }

  Duration get _duration => widget.onSeek != null && widget.knownDurationMs > 0
      ? Duration(milliseconds: widget.knownDurationMs)
      : widget.player.state.duration > Duration.zero
      ? widget.player.state.duration
      : Duration(milliseconds: widget.knownDurationMs);
  void _seek(int seconds) {
    unawaited(
      (widget.onSeek ?? widget.player.seek)(
        boundedSeek(
          widget.player.state.position +
              Duration(milliseconds: widget.positionOffsetMs),
          Duration(seconds: seconds),
          _duration,
        ),
      ),
    );
    _flash('${seconds > 0 ? "快进" : "后退"} ${seconds.abs()} 秒');
    _armHide();
  }

  void _boostStart() {
    if (_boost) return;
    _restoreRate = widget.player.state.rate;
    setState(() {
      _boost = true;
      _visible = false;
    });
    unawaited(widget.player.setRate(2));
  }

  void _boostEnd() {
    if (!_boost) return;
    unawaited(widget.player.setRate(_restoreRate));
    setState(() => _boost = false);
    _armHide();
  }

  Future<void> _settings() async {
    _hide?.cancel();
    setState(() => _informationOpen = false);
    final choice = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: const Text('播放设置')),
            for (final entry in [
              ('speed', '播放速度'),
              ('picture', '画面设置'),
              if (widget.onQuality != null) ('quality', '画质'),
              if (widget.onRoute != null) ('route', '播放线路'),
            ])
              ListTile(
                title: Text(entry.$2),
                onTap: () => Navigator.pop(context, entry.$1),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'speed':
        await _speed();
      case 'picture':
        await _picture();
      case 'quality':
        await _quality();
      case 'route':
        await _route();
    }
    if (mounted) _armHide();
  }

  Future<void> _quality() async {
    _hide?.cancel();
    final value = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('画质')),
            for (final value in widget.qualityOptions)
              ListTile(
                title: Text(value == 'original' ? '原画' : value.toUpperCase()),
                trailing:
                    widget.qualityLabel ==
                        (value == 'original' ? '原画' : value.toUpperCase())
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    );
    if (value != null) widget.onQuality?.call(value);
    _armHide();
  }

  Future<void> _speed() async {
    _hide?.cancel();
    final rate = await showAppBottomSheet<double>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('播放速度', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final value in [.5, .75, 1.0, 1.25, 1.5, 2.0, 3.0])
                    ChoiceChip(
                      label: Text('$value×'),
                      selected: widget.player.state.rate == value,
                      onSelected: (_) => Navigator.pop(context, value),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('长按画面临时以 2× 播放，松手恢复原速度。'),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (rate != null) await widget.player.setRate(rate);
    _armHide();
  }

  Future<void> _route() async {
    _hide?.cancel();
    final value = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('播放线路')),
            for (final route in ['direct', 'proxy'])
              ListTile(
                title: Text(route == 'direct' ? '直连' : '服务端中转'),
                trailing: widget.preferredRoute == route
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(context, route),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (value != null) widget.onRoute?.call(value);
    _armHide();
  }

  Future<void> _picture() async {
    _hide?.cancel();
    setState(() => _informationOpen = false);
    await showAppBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          void change(VoidCallback action) {
            setState(action);
            update(() {});
          }

          return SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ListTile(title: Text('画面设置')),
                  TextButton.icon(
                    icon: const Icon(Icons.rotate_right),
                    label: Text('顺时针旋转 90° · 当前 ${_quarterTurns * 90}°'),
                    onPressed: () => change(() {
                      _quarterTurns = (_quarterTurns + 1) % 4;
                      widget.onRotation?.call(_quarterTurns);
                    }),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final entry in [
                        ('原始比例', BoxFit.contain),
                        ('拉伸', BoxFit.fill),
                        ('铺满', BoxFit.cover),
                      ])
                        ChoiceChip(
                          label: Text(entry.$1),
                          selected: !_adjustPicture && _fit == entry.$2,
                          onSelected: (_) => change(() {
                            _fit = entry.$2;
                            _adjustPicture = false;
                          }),
                        ),
                      ChoiceChip(
                        label: const Text('自定义'),
                        selected: _adjustPicture,
                        onSelected: (_) => change(() {
                          _fit = BoxFit.contain;
                          _adjustPicture = true;
                        }),
                      ),
                    ],
                  ),
                  if (_adjustPicture) ...[
                    Text('缩放 ${(_zoom * 100).round()}%'),
                    Slider(
                      semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                      value: _zoom,
                      min: .5,
                      max: 3,
                      onChanged: (v) => change(() {
                        _zoom = v;
                      }),
                    ),
                    const Text('水平位置'),
                    Slider(
                      value: _panX,
                      min: -1,
                      max: 1,
                      onChanged: (v) => change(() {
                        _panX = v;
                      }),
                    ),
                    const Text('垂直位置'),
                    Slider(
                      value: _panY,
                      min: -1,
                      max: 1,
                      onChanged: (v) => change(() {
                        _panY = v;
                      }),
                    ),

                    const Text('关闭面板后可拖动画面调整位置'),
                  ],
                  TextButton(
                    onPressed: () => change(() {
                      _quarterTurns = 0;
                      _fit = BoxFit.contain;
                      _adjustPicture = false;
                      _zoom = 1;
                      _panX = _panY = 0;
                      widget.onRotation?.call(0);
                    }),
                    child: const Text('重置画面'),
                  ),
                  const Text('铺满会裁切边缘；原始比例保留完整画面。'),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (mounted) _armHide();
  }

  Widget _button(IconData icon, String label, VoidCallback action) =>
      IconButton(
        tooltip: label,
        onPressed: () {
          action();
          _armHide();
        },
        color: Colors.white,
        icon: Icon(icon),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) => ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Transform only the picture, never the controls or their hit targets.
          ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onScaleStart: !_locked && _adjustPicture
                    ? (_) => _hide?.cancel()
                    : null,
                onScaleUpdate: !_locked && _adjustPicture
                    ? (details) => setState(() {
                        _panX =
                            (_panX +
                                    details.focalPointDelta.dx /
                                        constraints.maxWidth *
                                        2)
                                .clamp(-1.0, 1.0);
                        _panY =
                            (_panY +
                                    details.focalPointDelta.dy /
                                        constraints.maxHeight *
                                        2)
                                .clamp(-1.0, 1.0);
                      })
                    : null,
                onScaleEnd: !_locked && _adjustPicture
                    ? (_) => _armHide()
                    : null,
                onTap: () {
                  setState(() {
                    _visible = _locked ? true : !_visible;
                    if (_visible) _bindPositions();
                  });
                  _armHide();
                },
                onDoubleTapDown: _locked
                    ? null
                    : (details) => _seek(
                        details.localPosition.dx < context.size!.width / 2
                            ? -10
                            : 10,
                      ),
                onDoubleTap: _locked ? null : () {},
                onLongPressStart: _locked ? null : (_) => _boostStart(),
                onLongPressEnd: _locked ? null : (_) => _boostEnd(),
                onLongPressCancel: _boostEnd,
                child: Transform.translate(
                  offset: Offset(
                    _adjustPicture ? _panX * constraints.maxWidth / 2 : 0,
                    _adjustPicture ? _panY * constraints.maxHeight / 2 : 0,
                  ),
                  child: Transform.scale(
                    scale: _adjustPicture ? _zoom : 1,
                    child: RotatedBox(
                      quarterTurns: _quarterTurns,
                      child:
                          widget.frameBuilder?.call(_fit) ??
                          Video(
                            controller: widget.controller,
                            fit: _fit,
                            controls: NoVideoControls,
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_locked && widget.qualityError != null)
            Positioned(
              top: 48,
              left: 12,
              right: 12,
              child: Material(
                color: Colors.black87,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '画质切换失败',
                        style: const TextStyle(color: Colors.white),
                      ),
                      if (widget.qualityError != null)
                        TextButton(
                          onPressed: widget.onQualityRetry,
                          child: const Text('重试'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (_locked && _visible)
            Positioned(
              left: 12,
              top: 48,
              child: _button(Icons.lock_open, '解锁播放器', () {
                setState(() {
                  _locked = false;
                  _visible = true;
                });
                _armHide();
              }),
            ),
          StreamBuilder<bool>(
            stream: widget.player.stream.buffering,
            initialData: widget.player.state.buffering,
            builder: (context, snapshot) =>
                widget.error == null &&
                    (widget.loading ||
                        widget.qualityBusy ||
                        snapshot.data == true)
                ? IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        color: Colors.black54,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              widget.qualityBusy
                                  ? '正在准备画质'
                                  : widget.loading
                                  ? '正在加载视频'
                                  : '正在缓冲',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                            StreamBuilder<Duration>(
                              stream: sampleLatest(
                                widget.player.stream.buffer,
                                const Duration(seconds: 1),
                              ),
                              initialData: widget.player.state.buffer,
                              builder: (_, buffered) => Text(
                                widget.qualityBusy
                                    ? '等待画质准备完成'
                                    : '缓冲 ${playbackBufferPercent(widget.player.state.position, widget.player.state.duration, buffered.data ?? Duration.zero)}%',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (!_locked && widget.error != null)
            Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                padding: const EdgeInsets.all(12),
                color: Colors.black87,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.error!,
                      style: const TextStyle(color: Colors.white),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    TextButton(
                      onPressed: widget.onRecovery,
                      child: const Text('重试 / 切换播放方式'),
                    ),
                  ],
                ),
              ),
            ),
          if (_boost || _hint != null)
            IgnorePointer(
              child: Align(
                alignment: const Alignment(0, -.55),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  color: Colors.black87,
                  child: Text(
                    _boost ? '2× 快进中' : _hint!,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          IgnorePointer(
            ignoring: !_visible || _locked,
            child: AnimatedOpacity(
              opacity: _visible && !_locked ? 1 : 0,
              duration: const Duration(milliseconds: 150),
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.topCenter,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.black54, Colors.transparent],
                        ),
                      ),
                      child: Row(
                        children: [
                          _button(
                            widget.fullscreen
                                ? Icons.fullscreen_exit
                                : Icons.arrow_back,
                            '返回',
                            widget.onBack,
                          ),
                          Expanded(
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          _button(Icons.lock_outline, '锁定播放器', () {
                            _boostEnd();
                            setState(() {
                              _locked = true;
                              _visible = true;
                              _informationOpen = false;
                            });
                            _armHide();
                          }),
                          _button(Icons.more_horiz, '更多', () {
                            _hide?.cancel();
                            setState(
                              () => _informationOpen = !_informationOpen,
                            );
                            if (!_informationOpen) _armHide();
                          }),
                        ],
                      ),
                    ),
                  ),
                  if (!widget.loading &&
                      !widget.qualityBusy &&
                      widget.error == null &&
                      !widget.player.state.buffering)
                    Positioned(
                      top: 48,
                      bottom: 76,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.collectionPlayback)
                              IconButton(
                                tooltip: '上一集',
                                onPressed: widget.onPrevious,
                                color: Colors.white,
                                disabledColor: Colors.white38,
                                icon: const Icon(Icons.skip_previous),
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                              )
                            else
                              _button(
                                Icons.replay_10,
                                '后退 10 秒',
                                () => _seek(-10),
                              ),
                            const SizedBox(width: 20),
                            StreamBuilder<bool>(
                              stream: widget.player.stream.playing,
                              initialData: widget.player.state.playing,
                              builder: (context, snapshot) => _button(
                                snapshot.data == true
                                    ? Icons.pause
                                    : Icons.play_arrow,
                                snapshot.data == true ? '暂停' : '播放',
                                () => unawaited(widget.player.playOrPause()),
                              ),
                            ),
                            const SizedBox(width: 20),
                            if (widget.collectionPlayback)
                              IconButton(
                                tooltip: '下一集',
                                onPressed: widget.onNext,
                                color: Colors.white,
                                disabledColor: Colors.white38,
                                icon: const Icon(Icons.skip_next),
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                              )
                            else
                              _button(
                                Icons.forward_10,
                                '快进 10 秒',
                                () => _seek(10),
                              ),
                          ],
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black54],
                        ),
                      ),
                      child: StreamBuilder<Duration>(
                        stream: _visible ? _positions : null,
                        key: ValueKey((_visible, widget.player)),
                        initialData: widget.player.state.position,
                        builder: (context, snapshot) {
                          final duration = _duration.inMilliseconds;
                          final position =
                              (_scrubbing ??
                                      ((snapshot.data ?? Duration.zero)
                                                  .inMilliseconds +
                                              widget.positionOffsetMs)
                                          .toDouble())
                                  .clamp(0, duration > 0 ? duration : 1)
                                  .toDouble();
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  height: 28,
                                  child: Slider(
                                    value: position,
                                    max: duration > 0 ? duration.toDouble() : 1,
                                    onChangeStart: duration <= 0
                                        ? null
                                        : (value) {
                                            _hide?.cancel();
                                            setState(() => _scrubbing = value);
                                          },
                                    onChanged: duration <= 0
                                        ? null
                                        : (value) => setState(
                                            () => _scrubbing = value,
                                          ),
                                    onChangeEnd: duration <= 0
                                        ? null
                                        : (value) {
                                            unawaited(
                                              (widget.onSeek ??
                                                  widget.player.seek)(
                                                Duration(
                                                  milliseconds: value.round(),
                                                ),
                                              ),
                                            );
                                            setState(() => _scrubbing = null);
                                            _armHide();
                                          },
                                  ),
                                ),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${formatDuration(position.round())} / ${duration > 0 ? formatDuration(duration) : "--:--"}',
                                        maxLines: 1,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    if (viewport.maxWidth < 360 ||
                                        MediaQuery.textScalerOf(
                                              context,
                                            ).scale(12) >
                                            16)
                                      _button(
                                        Icons.tune,
                                        '播放设置',
                                        () => unawaited(_settings()),
                                      )
                                    else ...[
                                      StreamBuilder<double>(
                                        stream: widget.player.stream.rate,
                                        initialData: widget.player.state.rate,
                                        builder: (context, value) => TextButton(
                                          onPressed: _speed,
                                          style: TextButton.styleFrom(
                                            foregroundColor: Colors.white,
                                          ),
                                          child: Text('${value.data ?? 1}×'),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed:
                                            widget.onQuality == null ||
                                                widget.loading
                                            ? null
                                            : _quality,
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          minimumSize: const Size(44, 48),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                          ),
                                        ),
                                        child: Text(widget.qualityLabel),
                                      ),
                                      TextButton(
                                        onPressed:
                                            widget.loading ||
                                                widget.onRoute == null
                                            ? null
                                            : _route,
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          disabledForegroundColor:
                                              Colors.white54,
                                          minimumSize: const Size(44, 48),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                        ),
                                        child: Text(widget.routeLabel),
                                      ),
                                    ],
                                    _button(
                                      widget.fullscreen
                                          ? Icons.fullscreen_exit
                                          : Icons.fullscreen,
                                      widget.fullscreen ? '退出全屏' : '全屏',
                                      widget.onFullscreen,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_informationOpen)
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              bottom: 88,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: Material(
                    color: const Color(0xCC101722),
                    borderRadius: BorderRadius.circular(10),
                    clipBehavior: Clip.antiAlias,
                    child: Theme(
                      data: Theme.of(context).copyWith(
                        brightness: Brightness.dark,
                        textTheme: Theme.of(context).textTheme.apply(
                          bodyColor: Colors.white,
                          displayColor: Colors.white,
                        ),
                        iconTheme: const IconThemeData(color: Colors.white),
                      ),
                      child: PlaybackInformation(
                        read:
                            widget.information ??
                            () => {
                              '标题': widget.title,
                              '播放方式': widget.routeLabel,
                            },
                        onClose: () {
                          setState(() => _informationOpen = false);
                          _armHide();
                        },
                        onPicture: () => unawaited(_picture()),
                        onRecovery: widget.onRecovery,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
