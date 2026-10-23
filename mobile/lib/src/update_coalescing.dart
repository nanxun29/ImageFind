import 'dart:async';

/// Equality for the JSON-like snapshots exchanged with the transfer engine.
bool sameSnapshot(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every(
          (key) => b.containsKey(key) && sameSnapshot(a[key], b[key]),
        );
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameSnapshot(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Emit the latest value at most once per interval. Cancellation detaches from
/// the source immediately, including when a hidden player removes its controls.
Stream<T> sampleLatest<T>(Stream<T> source, Duration interval) =>
    Stream<T>.multi((controller) {
      Timer? timer;
      T? latest;
      var pending = false;
      void flush() {
        timer = null;
        if (pending) {
          pending = false;
          controller.add(latest as T);
        }
      }

      final subscription = source.listen(
        (value) {
          latest = value;
          pending = true;
          timer ??= Timer(interval, flush);
        },
        onError: controller.addError,
        onDone: () {
          timer?.cancel();
          flush();
          controller.close();
        },
      );
      controller.onCancel = () async {
        timer?.cancel();
        await subscription.cancel();
      };
      controller.onPause = subscription.pause;
      controller.onResume = subscription.resume;
    }, isBroadcast: source.isBroadcast);

/// A structural selector for JSON-like data. Used only by Riverpod selectors,
/// not as a hash-table key.
class SnapshotValue {
  const SnapshotValue(this.value);
  final Object? value;
  @override
  bool operator ==(Object other) =>
      other is SnapshotValue && sameSnapshot(value, other.value);
  @override
  int get hashCode => 0;
}
