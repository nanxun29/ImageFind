import 'dart:async';

/// One dispatched command and one replaceable target; old queued seeks never run.
class LatestSeekCoordinator {
  LatestSeekCoordinator(
    this.apply, {
    this.timeout = const Duration(seconds: 15),
  });
  final Future<void> Function(Duration) apply;
  final Duration timeout;
  (Duration, Completer<void>)? _pending;
  bool _running = false, _closed = false;
  Future<void> submit(Duration target) {
    if (_closed) return Future.value();
    _pending?.$2.complete();
    final done = Completer<void>();
    _pending = (target, done);
    if (!_running) unawaited(_drain());
    return done.future;
  }

  Future<void> _drain() async {
    _running = true;
    try {
      while (!_closed && _pending != null) {
        final next = _pending!;
        _pending = null;
        try {
          await apply(next.$1).timeout(timeout);
          next.$2.complete();
        } catch (error, stack) {
          next.$2.completeError(error, stack);
        }
      }
    } finally {
      _running = false;
    }
  }

  void close() {
    _closed = true;
    _pending?.$2.complete();
    _pending = null;
  }
}
