import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'models.dart';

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
    this.knownDurationMs = 0,
    this.error,
    this.frameBuilder,
  });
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
  final _transform = TransformationController();
  Timer? _hide;
  bool _visible = true;
  bool _boost = false;
  double _restoreRate = 1;
  double? _scrubbing;
  BoxFit _fit = BoxFit.contain;
  String? _hint;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _armHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    _hintTimer?.cancel();
    _transform.dispose();
    if (_boost) unawaited(widget.player.setRate(_restoreRate));
    super.dispose();
  }

  void _armHide() {
    _hide?.cancel();
    if (_boost || _scrubbing != null) return;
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

  Duration get _duration => widget.player.state.duration > Duration.zero
      ? widget.player.state.duration
      : Duration(milliseconds: widget.knownDurationMs);
  void _seek(int seconds) {
    unawaited(
      widget.player.seek(
        boundedSeek(
          widget.player.state.position,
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

  Future<void> _speed() async {
    _hide?.cancel();
    final rate = await showModalBottomSheet<double>(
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
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black,
    child: Stack(
      fit: StackFit.expand,
      children: [
        // Transform only the picture, never the controls or their hit targets.
        InteractiveViewer(
          transformationController: _transform,
          minScale: 1,
          maxScale: 4,
          panEnabled: true,
          onInteractionStart: (_) {
            _hide?.cancel();
          },
          onInteractionEnd: (_) {
            _armHide();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              setState(() => _visible = !_visible);
              _armHide();
            },
            onDoubleTapDown: (details) => _seek(
              details.localPosition.dx < context.size!.width / 2 ? -10 : 10,
            ),
            onDoubleTap: () {},
            onLongPressStart: (_) => _boostStart(),
            onLongPressEnd: (_) => _boostEnd(),
            onLongPressCancel: _boostEnd,
            child:
                widget.frameBuilder?.call(_fit) ??
                Video(
                  controller: widget.controller,
                  fit: _fit,
                  controls: NoVideoControls,
                ),
          ),
        ),
        StreamBuilder<bool>(
          stream: widget.player.stream.buffering,
          initialData: widget.player.state.buffering,
          builder: (context, snapshot) =>
              widget.error == null && (widget.loading || snapshot.data == true)
              ? const IgnorePointer(
                  child: Center(
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (widget.error != null)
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
          ignoring: !_visible,
          child: AnimatedOpacity(
            opacity: _visible ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            child: Stack(
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: ColoredBox(
                    color: Colors.black54,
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
                        PopupMenuButton<String>(
                          tooltip: '播放选项',
                          iconColor: Colors.white,
                          onSelected: (value) {
                            if (value == 'recover') {
                              widget.onRecovery();
                              return;
                            }
                            setState(() {
                              _fit = value == 'fill'
                                  ? BoxFit.cover
                                  : BoxFit.contain;
                              _transform.value = Matrix4.identity();
                            });
                            _armHide();
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'fit',
                              child: Text('适应画面 / 重置缩放'),
                            ),
                            PopupMenuItem(value: 'fill', child: Text('填满画面')),
                            PopupMenuItem(
                              value: 'recover',
                              child: Text('重试 / 切换播放方式'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if (!widget.loading && widget.error == null)
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _button(Icons.replay_10, '后退 10 秒', () => _seek(-10)),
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
                        _button(Icons.forward_10, '快进 10 秒', () => _seek(10)),
                      ],
                    ),
                  ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: ColoredBox(
                    color: Colors.black54,
                    child: StreamBuilder<Duration>(
                      stream: widget.player.stream.position,
                      initialData: widget.player.state.position,
                      builder: (context, snapshot) {
                        final duration = _duration.inMilliseconds;
                        final position =
                            (_scrubbing ??
                                    (snapshot.data ?? Duration.zero)
                                        .inMilliseconds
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
                                      : (value) =>
                                            setState(() => _scrubbing = value),
                                  onChangeEnd: duration <= 0
                                      ? null
                                      : (value) {
                                          unawaited(
                                            widget.player.seek(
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
      ],
    ),
  );
}
