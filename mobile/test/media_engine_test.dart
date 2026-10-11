import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/media_engine.dart';

void _reportsReady(SendPort port) => port.send(true);

void _reportsFailure(SendPort port) => port.send(false);

/// Mimics media_kit's Android helper: never returns on its own.
void _neverReturns(SendPort port) {
  sleep(const Duration(seconds: 3));
  port.send(true);
}

void main() {
  test('probe reports success once the engine starts', () async {
    final ready = await probeMediaEngine(
      entry: _reportsReady,
      timeout: const Duration(seconds: 10),
    );

    expect(ready, isTrue);
  });

  test('probe reports failure instead of throwing', () async {
    final ready = await probeMediaEngine(
      entry: _reportsFailure,
      timeout: const Duration(seconds: 10),
    );

    expect(ready, isFalse);
  });

  test('probe gives up on a blocked engine instead of hanging', () async {
    final stopwatch = Stopwatch()..start();

    final ready = await probeMediaEngine(
      entry: _neverReturns,
      timeout: const Duration(milliseconds: 300),
    );
    stopwatch.stop();

    expect(ready, isFalse);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('ensureMediaEngine never blocks the caller', () async {
    resetMediaEngineForTesting();

    final result = await ensureMediaEngine()
        .then<Object?>((_) => 'ready')
        .catchError((Object error) => error)
        .timeout(const Duration(seconds: 30));

    // On a host without libmpv the probe fails and a typed error is surfaced;
    // either way the call must settle instead of wedging the UI isolate.
    expect(result, anyOf('ready', isA<MediaEngineException>()));
  });

  test('ensureMediaEngine notifies about an unusable engine', () async {
    resetMediaEngineForTesting();

    final result = await ensureMediaEngine()
        .then<Object?>((_) => null)
        .catchError((Object error) => error)
        .timeout(const Duration(seconds: 30));

    if (result is MediaEngineException) {
      expect(result.message, contains('媒体引擎'));
    }
  });
}
