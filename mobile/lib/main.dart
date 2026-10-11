import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/app.dart';
import 'src/background_transfer.dart';

@pragma('vm:entry-point')
void backgroundTransferMain() {
  unawaited(runBackgroundTransfers());
}

/// Starts the app.
///
/// `runApp` must never be gated behind native/engine initialization: anything
/// that blocks or throws before the first frame leaves the Android launch window
/// (`android/app/src/main/res/drawable/launch_background.xml`, plain white) on
/// screen forever. The media engine (`package:media_kit`) is therefore
/// initialized lazily through `ensureMediaEngine()` where it is actually used,
/// never here.
void main() {
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    previousOnError?.call(details);
    debugPrint('[imagefind] ${details.exceptionAsString()}');
  };
  ErrorWidget.builder = (details) =>
      StartupErrorPanel(message: details.exceptionAsString());
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      runApp(const ProviderScope(child: ImageFindApp()));
    },
    (error, stack) {
      debugPrint('[imagefind] $error\n$stack');
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'imagefind startup',
        ),
      );
    },
  );
}

/// Rendered in place of any widget whose build fails, so a rendering failure is
/// visible instead of a blank screen.
///
/// Deliberately built without `Material`/`Theme`/`MediaQuery` ancestors: this
/// widget can be created above `MaterialApp`, where those are unavailable.
class StartupErrorPanel extends StatelessWidget {
  const StartupErrorPanel({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFFF7F7F4),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '界面加载失败',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFF13171E),
                  fontSize: 17,
                  height: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF525252),
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '请重启应用；若反复出现，请把以上信息反馈给我们。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFF525252),
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
