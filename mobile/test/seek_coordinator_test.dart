import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:imagefind_mobile/src/seek_coordinator.dart';
import 'package:imagefind_mobile/src/direct_media.dart';

void main() {
  test('a media reload can replace a closed coordinator', () async {
    final applied = <Duration>[];
    var coordinator = LatestSeekCoordinator((target) async {
      applied.add(target);
    });
    coordinator.close();
    coordinator = LatestSeekCoordinator((target) async {
      applied.add(target);
    });
    await coordinator.submit(const Duration(seconds: 20));
    expect(applied, [const Duration(seconds: 20)]);
    coordinator.close();
  });
  test('a stalled dispatch times out and releases the latest target', () async {
    final applied = <Duration>[];
    final coordinator = LatestSeekCoordinator((target) async {
      applied.add(target);
      if (applied.length == 1) await Completer<void>().future;
    }, timeout: const Duration(milliseconds: 20));
    final first = coordinator.submit(const Duration(seconds: 1));
    final failure = expectLater(first, throwsA(isA<TimeoutException>()));
    final latest = coordinator.submit(const Duration(seconds: 8));
    await failure;
    await latest;
    expect(applied, [const Duration(seconds: 1), const Duration(seconds: 8)]);
    coordinator.close();
  });
  test('rapid seeks execute the active and latest target only', () async {
    final release = Completer<void>();
    final applied = <Duration>[];
    final coordinator = LatestSeekCoordinator((target) async {
      applied.add(target);
      if (applied.length == 1) await release.future;
    });
    final first = coordinator.submit(const Duration(seconds: 1));
    final superseded = coordinator.submit(const Duration(seconds: 2));
    final last = coordinator.submit(const Duration(seconds: 3));
    release.complete();
    await Future.wait([first, superseded, last]);
    expect(applied, [const Duration(seconds: 1), const Duration(seconds: 3)]);
    coordinator.close();
  });
  test(
    'cancelled queued reads release their position without starving latest demand',
    () async {
      final gate = PlaybackReadGate(), release = Completer<void>();
      final a = gate.run(CancelToken(), () => release.future);
      final b = gate.run(CancelToken(), () => release.future);
      final obsolete = CancelToken();
      final c = gate.run(
        obsolete,
        () async => fail('cancelled work must not start'),
      );
      final cancelled = expectLater(c, throwsA(isA<DirectMediaException>()));
      obsolete.cancel();
      await cancelled;
      var ran = false;
      final latest = gate.run(CancelToken(), () async {
        ran = true;
      });
      release.complete();
      await Future.wait([a, b, latest]);
      expect(ran, true);
      expect(gate.peak, 2);
      expect(gate.active, 0);
    },
  );
}
