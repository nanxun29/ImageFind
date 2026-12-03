import 'overlay_sheet.dart';
import 'dart:async';
import 'update_coalescing.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    this.onQuickMarker,
    this.markerSaving = false,
    this.waitingForMedia = false,
    this.seeking = false,
    this.cachedSeek = false,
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
    this.pendingSeek,
    this.onQueue,
    this.onOrientation,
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
  final VoidCallback? onQuickMarker;
  final bool markerSaving;
  final bool collectionPlayback;
  final VoidCallback? onPrevious, onNext, onQueue, onOrientation;
  final Duration? pendingSeek;
  final Player player;
  final VideoController controller;
  final String title;
  final bool loading, fullscreen;
  final bool waitingForMedia, seeking, cachedSeek;
  final int knownDurationMs;
  final String? error;
  final Widget Function(BoxFit fit)? frameBuilder;
  final VoidCallback onFullscreen, onBack, onRecovery;
  @override
  State<PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<PlayerSurface>
    with WidgetsBindingObserver {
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
  Timer? _bufferingDelay;
  bool _showBuffering = false;
  double _pinchStart = 1;
  bool _pinching = false;

  void _listenBuffering() {
    _bufferingSubscription?.cancel();
    _bufferingDelay?.cancel();
    _showBuffering = false;
    void update(bool buffering) {
      _bufferingDelay?.cancel();
      if (!mounted) return;
      if (!buffering) {
        if (_showBuffering) setState(() => _showBuffering = false);
        return;
      }
      _bufferingDelay = Timer(
        Duration(milliseconds: widget.cachedSeek ? 300 : 150),
        () {
          if (mounted && widget.player.state.buffering)
            setState(() => _showBuffering = true);
        },
      );
    }

    _bufferingSubscription = widget.player.stream.buffering.listen(update);
    update(widget.player.state.buffering);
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
  static const _display = MethodChannel('imagefind/display');
  double _brightness = .5;
  bool _brightnessReady = false;
  bool _brightnessAdjusted = false;
  bool _gestureLeft = false;
  double _gestureLevel = 0;
  double _gestureStartMs = 0;

  Future<void> _readBrightness({bool preserve = false}) async {
    try {
      final value = await _display.invokeMethod<double>('brightness');
      if (mounted && value != null) {
        if (!preserve) _brightness = value;
        _brightnessReady = true;
      }
    } on PlatformException catch (_) {
      // A failed native control is reported if the user tries to adjust it.
    } on MissingPluginException catch (_) {}
  }

  Future<void> _setBrightness(double value) async {
    try {
      await _display.invokeMethod<void>('setBrightness', value);
      _brightnessAdjusted = true;
    } on PlatformException catch (_) {
      if (mounted) _flash('无法调整亮度，请使用系统亮度设置');
    } on MissingPluginException catch (_) {
      if (mounted) _flash('当前设备不支持调节亮度');
    }
  }

  Future<void> _restoreBrightness() async {
    try {
      await _display.invokeMethod<void>('restoreBrightness');
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
  }

  double _gestureDx = 0;
  double _gestureDy = 0;
  bool? _horizontalGesture;
  String? _hint;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenBuffering();
    unawaited(_readBrightness());
    _quarterTurns = widget.rotationTurns;
    _bindPositions();
    _armHide();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    if (_brightnessReady) unawaited(_restoreBrightness());
    _bufferingSubscription?.cancel();
    _bufferingDelay?.cancel();
    _hintTimer?.cancel();
    if (_boost) unawaited(widget.player.setRate(_restoreRate));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_brightnessAdjusted) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(_restoreBrightness());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(
        _readBrightness(preserve: true).then((_) async {
          if (mounted) await _setBrightness(_brightness);
        }),
      );
    }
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
            const ListTile(title: Text('播放选项')),
            for (final entry in [
              ('speed', '播放速度'),
              ('picture', '画面设置'),
              ('information', '播放信息'),
              if (widget.onQuality != null) ('quality', '画质'),
            ])
              ListTile(
                leading: Icon(switch (entry.$1) {
                  'speed' => Icons.speed,
                  'picture' => Icons.aspect_ratio,
                  'quality' => Icons.high_quality_outlined,
                  _ => Icons.settings_outlined,
                }),
                title: Text(entry.$2),
                onTap: () => Navigator.pop(context, entry.$1),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'information':
        setState(() => _informationOpen = true);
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
            ListTile(
              title: Text('当前线路：${widget.routeLabel}'),
              subtitle: const Text('优先线路'),
            ),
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
                  const Text('铺满会裁切画面'),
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
                key: const Key('player-picture-gestures'),
                behavior: HitTestBehavior.opaque,
                onScaleStart: _locked
                    ? null
                    : (details) {
                        _hide?.cancel();
                        _pinchStart = _zoom;
                        _pinching = false;
                        _gestureLeft =
                            details.localFocalPoint.dx <
                            constraints.maxWidth / 2;
                        _gestureLevel = _gestureLeft
                            ? _brightness
                            : widget.player.state.volume / 100;
                        _gestureStartMs =
                            (widget.player.state.position.inMilliseconds +
                                    widget.positionOffsetMs)
                                .toDouble();
                        _gestureDx = 0;
                        _gestureDy = 0;
                        _horizontalGesture = null;
                      },
                onScaleUpdate: _locked
                    ? null
                    : (details) {
                        if (details.pointerCount >= 2) {
                          setState(() {
                            _pinching = true;
                            _adjustPicture = true;
                            _zoom = (_pinchStart * details.scale).clamp(
                              1.0,
                              4.0,
                            );
                            _scrubbing = null;
                          });
                        }
                        if (_pinching || _adjustPicture || _zoom > 1.01) {
                          setState(() {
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
                          });
                          return;
                        }
                        if (details.pointerCount != 1) return;
                        _gestureDx += details.focalPointDelta.dx;
                        _gestureDy += details.focalPointDelta.dy;
                        if (_horizontalGesture == null &&
                            (_gestureDx.abs() >= 8 || _gestureDy.abs() >= 8)) {
                          _horizontalGesture =
                              _gestureDx.abs() > _gestureDy.abs();
                        }
                        if (_horizontalGesture == false) {
                          final level =
                              (_gestureLevel -
                                      _gestureDy / constraints.maxHeight)
                                  .clamp(0.0, 1.0);
                          if (_gestureLeft) {
                            if (!_brightnessReady) {
                              _flash('当前设备不支持调节亮度');
                              return;
                            }
                            _brightness = level;
                            unawaited(_setBrightness(level));
                          } else {
                            unawaited(widget.player.setVolume(level * 100));
                          }
                          _flash(
                            '${_gestureLeft ? '亮度' : '音量'} ${(level * 100).round()}%',
                          );
                          return;
                        }
                        if (_horizontalGesture != true ||
                            _duration <= Duration.zero)
                          return;
                        final target =
                            (_gestureStartMs +
                                    _gestureDx / constraints.maxWidth * 120000)
                                .clamp(0, _duration.inMilliseconds)
                                .toDouble();
                        setState(() => _scrubbing = target);
                        _flash('跳转至 ${formatDuration(target.round())}');
                      },
                onScaleEnd: _locked
                    ? null
                    : (_) {
                        final target = _scrubbing;
                        setState(() => _scrubbing = null);
                        if (!_pinching && !_adjustPicture && target != null) {
                          unawaited(
                            (widget.onSeek ?? widget.player.seek)(
                              Duration(milliseconds: target.round()),
                            ),
                          );
                        }
                        _armHide();
                      },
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
          if (widget.fullscreen &&
              _visible &&
              !_locked &&
              widget.onQuickMarker != null)
            Align(
              alignment: Alignment.centerRight,
              child: SafeArea(
                minimum: const EdgeInsets.only(right: 8),
                child: IconButton(
                  tooltip: '快速标记当前时间',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    disabledForegroundColor: Colors.white54,
                  ),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: widget.markerSaving
                      ? null
                      : () {
                          widget.onQuickMarker!();
                          _armHide();
                        },
                  color: Colors.white,
                  icon: Icon(
                    widget.markerSaving
                        ? Icons.hourglass_top
                        : Icons.bookmark_add_outlined,
                  ),
                ),
              ),
            ),
          if (_visible)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _button(
                  _locked ? Icons.lock_outline : Icons.lock_open,
                  _locked ? '解锁播放器' : '锁定播放器',
                  () {
                    _boostEnd();
                    setState(() {
                      _locked = !_locked;
                      _visible = true;
                      _informationOpen = false;
                    });
                  },
                ),
              ),
            ),
          if (widget.error == null &&
              (widget.loading ||
                  widget.waitingForMedia ||
                  widget.qualityBusy ||
                  (_showBuffering &&
                      (widget.player.state.playing || widget.seeking)) ||
                  (widget.seeking && !widget.cachedSeek)))
            IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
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
                            : widget.loading || widget.waitingForMedia
                            ? (widget.waitingForMedia ? '等待媒体响应' : '正在连接直链')
                            : widget.seeking
                            ? '正在跳转'
                            : '正在缓冲',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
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
                          _button(Icons.arrow_back, '返回', widget.onBack),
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
                          _button(
                            Icons.more_horiz,
                            '更多播放设置',
                            () => unawaited(_settings()),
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
                                      widget.pendingSeek?.inMilliseconds
                                          .toDouble() ??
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
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${formatDuration(position.round())} / ${duration > 0 ? formatDuration(duration) : "--:--"}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    if (widget.fullscreen)
                                      _button(
                                        Icons.screen_rotation,
                                        '横屏 / 竖屏',
                                        () => widget.onOrientation?.call(),
                                      ),
                                  ],
                                ),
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
                                    if (widget.collectionPlayback ||
                                        widget.onPrevious != null)
                                      IconButton(
                                        tooltip: '上一集',
                                        onPressed: widget.onPrevious,
                                        color: Colors.white,
                                        icon: const Icon(Icons.skip_previous),
                                      ),
                                    StreamBuilder<bool>(
                                      stream: widget.player.stream.playing,
                                      initialData: widget.player.state.playing,
                                      builder: (_, value) => _button(
                                        value.data == true
                                            ? Icons.pause
                                            : Icons.play_arrow,
                                        value.data == true ? '暂停' : '播放',
                                        () => unawaited(
                                          widget.player.playOrPause(),
                                        ),
                                      ),
                                    ),
                                    if (widget.collectionPlayback ||
                                        widget.onNext != null)
                                      IconButton(
                                        tooltip: '下一集',
                                        onPressed: widget.onNext,
                                        color: Colors.white,
                                        icon: const Icon(Icons.skip_next),
                                      ),
                                    const Spacer(),
                                    _button(
                                      Icons.playlist_play,
                                      '播放队列',
                                      () => widget.onQueue?.call(),
                                    ),
                                    if (viewport.maxWidth >= 384)
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          fixedSize: const Size(48, 48),
                                          minimumSize: const Size(48, 48),
                                          padding: EdgeInsets.zero,
                                        ),
                                        onPressed: () => unawaited(_speed()),
                                        child: FittedBox(
                                          child: Text(
                                            '${widget.player.state.rate}×',
                                            style: const TextStyle(
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ),
                                    Tooltip(
                                      message: '播放线路：${widget.routeLabel}',
                                      child: IconButton(
                                        onPressed:
                                            widget.onRoute == null ||
                                                widget.loading
                                            ? null
                                            : _route,
                                        color: Colors.white,
                                        disabledColor: Colors.white70,
                                        icon: Icon(
                                          widget.routeLabel == '离线'
                                              ? Icons.offline_pin_outlined
                                              : widget.routeLabel == '直连'
                                              ? Icons.link
                                              : Icons.cloud_outlined,
                                        ),
                                      ),
                                    ),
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
          if (_visible &&
              !_locked &&
              (_zoom > 1.01 || _panX != 0 || _panY != 0))
            Positioned(
              bottom: widget.fullscreen ? 156 : 120,
              left: 0,
              right: 0,
              child: Center(
                child: IconButton(
                  tooltip: '还原画面',
                  color: Colors.white,
                  icon: const Icon(Icons.fit_screen),
                  onPressed: () => setState(() {
                    _zoom = 1;
                    _panX = _panY = 0;
                    _adjustPicture = false;
                  }),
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
