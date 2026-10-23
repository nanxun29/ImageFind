import 'dart:async';

/// Cooperative cancellation shared by the upload engine and the transport.
///
/// The engine owns one token per task.  Pausing a task cancels the token, which
/// aborts the in-flight chunk request without turning a deliberate pause into a
/// user-visible failure.  Deliberately independent of `dio` so tests can drive
/// the engine with a fake transport.
class UploadCancellationToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }

  /// Runs [listener] immediately when already cancelled, otherwise on cancel.
  void onCancel(void Function() listener) {
    if (isCancelled) {
      listener();
      return;
    }
    unawaited(whenCancelled.then((_) => listener()));
  }
}

/// Raised when the server no longer knows the task we are appending chunks to.
///
/// The engine reacts by creating a fresh task instead of failing the upload.
class UploadTaskGone implements Exception {
  const UploadTaskGone(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised when the user paused (or the app backgrounded) the running task.
class UploadPaused implements Exception {
  const UploadPaused();

  @override
  String toString() => '已暂停';
}
