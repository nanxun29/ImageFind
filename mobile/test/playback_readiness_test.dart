import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/playback_readiness.dart';

void main() {
  test(
    'opening at the saved position does not require a zero position event',
    () async {
      final positions = StreamController<Duration>.broadcast();
      final durations = StreamController<Duration>.broadcast();
      var ready = false;
      final attempt = PlaybackReadiness(
        positions: positions.stream,
        durations: durations.stream,
        firstFrame: Future.value(),
        start: const Duration(seconds: 40),
        onReady: () => ready = true,
        onTimeout: () => fail('unexpected timeout'),
      );
      positions.add(const Duration(seconds: 12));
      await Future<void>.delayed(Duration.zero);
      expect(ready, false);
      positions.add(const Duration(milliseconds: 40100));
      await Future<void>.delayed(Duration.zero);
      expect(ready, true);
      attempt.dispose();
      await positions.close();
      await durations.close();
    },
  );
  test(
    'cached old frame and old progress cannot finish a new attempt',
    () async {
      final positions = StreamController<Duration>.broadcast(),
          durations = StreamController<Duration>.broadcast();
      var ready = 0;
      final attempt = PlaybackReadiness(
        positions: positions.stream,
        durations: durations.stream,
        firstFrame: Future.value(),
        onReady: () => ready++,
        onTimeout: () => fail('unexpected timeout'),
      );
      positions.add(const Duration(seconds: 30));
      await Future<void>.delayed(Duration.zero);
      expect(ready, 0);
      positions.add(Duration.zero);
      positions.add(const Duration(milliseconds: 200));
      await Future<void>.delayed(Duration.zero);
      expect(ready, 1);
      attempt.dispose();
      await positions.close();
      await durations.close();
    },
  );
  test(
    'replacement disposes old waiters and deadline reports a bounded failure',
    () async {
      final positions = StreamController<Duration>.broadcast(),
          durations = StreamController<Duration>.broadcast(),
          frame = Completer<void>();
      var ready = 0, timedOut = 0;
      final old = PlaybackReadiness(
        positions: positions.stream,
        durations: durations.stream,
        firstFrame: frame.future,
        onReady: () => ready++,
        onTimeout: () => fail('disposed attempt timed out'),
        deadline: const Duration(milliseconds: 10),
      );
      old.dispose();
      final current = PlaybackReadiness(
        positions: positions.stream,
        durations: durations.stream,
        firstFrame: Completer<void>().future,
        onReady: () => ready++,
        onTimeout: () => timedOut++,
        deadline: const Duration(milliseconds: 20),
      );
      positions.add(Duration.zero);
      positions.add(const Duration(seconds: 1));
      frame.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ready, 0);
      expect(timedOut, 1);
      current.dispose();
      await positions.close();
      await durations.close();
    },
  );
  test(
    'paused opening can display a first frame without advancing playback',
    () async {
      final positions = StreamController<Duration>.broadcast(),
          durations = StreamController<Duration>.broadcast();
      var ready = 0;
      final attempt = PlaybackReadiness(
        positions: positions.stream,
        durations: durations.stream,
        firstFrame: Future.value(),
        play: false,
        onReady: () => ready++,
        onTimeout: () => fail('unexpected timeout'),
      );
      positions.add(Duration.zero);
      durations.add(const Duration(minutes: 2));
      await Future<void>.delayed(Duration.zero);
      expect(ready, 1);
      attempt.dispose();
      await positions.close();
      await durations.close();
    },
  );
}
