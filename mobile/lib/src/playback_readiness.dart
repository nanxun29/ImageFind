import 'dart:async';

/// One load attempt owns its subscriptions and deadline. Old attempts cannot
/// publish readiness after another video/route has replaced them.
class PlaybackReadiness {
  PlaybackReadiness({
    required Stream<Duration> positions,
    required Stream<Duration> durations,
    required Future<void> firstFrame,
    required this.onReady,
    required this.onTimeout,
    bool play = true,
    Duration start = Duration.zero,
    Duration deadline = const Duration(seconds: 18),
  }) : _play = play {
    _positions = positions.listen((value) {
      if (start == Duration.zero) {
        if (value == Duration.zero) _reset = true;
        if (_reset && value > Duration.zero) _progress = true;
      } else if (value > Duration.zero &&
          (value - start).inMilliseconds.abs() <= 500) {
        _reset = true;
        _progress = true;
      }
      _check();
    });
    _durations = durations.listen((value) {
      _duration = value > Duration.zero;
      _check();
    });
    firstFrame.then((_) {
      if (!_closed) {
        _frame = true;
        _check();
      }
    }, onError: (Object _) {});
    _timer = Timer(deadline, () {
      if (!_closed) {
        _finish();
        onTimeout();
      }
    });
  }
  final void Function() onReady, onTimeout;
  final bool _play;
  bool _reset = false,
      _progress = false,
      _frame = false,
      _duration = false,
      _closed = false;
  StreamSubscription<Duration>? _positions, _durations;
  Timer? _timer;
  void _check() {
    if (!_closed && _frame && (_progress || (!_play && _reset && _duration))) {
      _finish();
      onReady();
    }
  }

  void _finish() {
    _closed = true;
    _timer?.cancel();
    unawaited(_positions?.cancel());
    unawaited(_durations?.cancel());
  }

  void dispose() => _finish();
}
