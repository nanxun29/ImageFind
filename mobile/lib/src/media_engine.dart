import 'dart:async';
import 'dart:isolate';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Raised when the bundled native media engine cannot be started.
class MediaEngineException implements Exception {
  const MediaEngineException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// How long the isolated probe may take before the engine is declared unusable.
const Duration mediaEngineProbeTimeout = Duration(seconds: 10);

/// Entry point of the probe isolate. Must stay a top-level function so it can be
/// injected (and therefore tested) and sent through `Isolate.spawn`.
typedef MediaEngineProbeEntry = void Function(SendPort port);

void mediaEngineProbeEntry(SendPort port) {
  try {
    MediaKit.ensureInitialized();
    port.send(true);
  } catch (_) {
    port.send(false);
  }
}

/// Runs `MediaKit.ensureInitialized()` in a disposable isolate and reports
/// whether it completed before [timeout].
///
/// `MediaKit.ensureInitialized()` reaches media_kit's Android helper, which
/// waits for the JNI `JavaVM` inside an unbounded
/// `while (true) { ...; sleep(20ms) }` retry loop
/// (`media_kit/lib/src/player/native/utils/android_helper.dart`). Once the
/// engine attaches, the call is fast; if it never becomes available the loop
/// never returns. Probing off-isolate turns that hang into a bounded failure
/// instead of a permanently blank app.
Future<bool> probeMediaEngine({
  MediaEngineProbeEntry entry = mediaEngineProbeEntry,
  Duration timeout = mediaEngineProbeTimeout,
}) async {
  final port = ReceivePort();
  final completed = Completer<bool>();
  Isolate? isolate;
  StreamSubscription<dynamic>? subscription;
  subscription = port.listen(
    (message) {
      if (!completed.isCompleted) completed.complete(message == true);
    },
    onError: (_) {
      if (!completed.isCompleted) completed.complete(false);
    },
    onDone: () {
      if (!completed.isCompleted) completed.complete(false);
    },
  );
  try {
    isolate = await Isolate.spawn(
      entry,
      port.sendPort,
      debugName: 'imagefind-media-engine',
    );
    return await completed.future.timeout(timeout);
  } on TimeoutException {
    return false;
  } catch (_) {
    return false;
  } finally {
    isolate?.kill(priority: Isolate.immediate);
    await subscription.cancel();
    port.close();
  }
}

bool _ready = false;
Future<void>? _pending;

/// Whether [ensureMediaEngine] already succeeded.
bool get mediaEngineReady => _ready;

/// Starts `package:media_kit` at most once, without ever blocking the caller.
///
/// The probe runs first, so the real (synchronous, potentially unbounded) call
/// only ever happens on a process where the native side is already up. A failed
/// attempt clears the cached future so the UI can offer an explicit retry.
Future<void> ensureMediaEngine() {
  if (_ready) return Future<void>.value();
  return _pending ??= _startMediaEngine();
}

Future<void> _startMediaEngine() async {
  final available = await probeMediaEngine();
  if (!available) {
    _pending = null;
    throw const MediaEngineException(
      '媒体引擎初始化超时：设备未能就绪原生播放库（libmpv）。请重试，或选择由服务器代理播放。',
    );
  }
  try {
    MediaKit.ensureInitialized();
    _ready = true;
  } catch (error) {
    _pending = null;
    throw MediaEngineException('媒体引擎不可用：$error');
  }
}

/// Test seam: forgets the cached state so each test starts clean.
void resetMediaEngineForTesting() {
  _ready = false;
  _pending = null;
}

/// Android's direct Surface output avoids the EGL renderer on devices where
/// GPU context creation fails. Software decoding retains the regular renderer.
VideoController createPlaybackVideoController(
  Player player, {
  bool surfaceOutput = false,
  bool softwareDecode = false,
}) => VideoController(
  player,
  configuration: VideoControllerConfiguration(
    vo: Platform.isAndroid && surfaceOutput ? 'mediacodec_embed' : null,
    hwdec: Platform.isAndroid && surfaceOutput
        ? 'mediacodec'
        : softwareDecode
        ? 'no'
        : null,
  ),
);
