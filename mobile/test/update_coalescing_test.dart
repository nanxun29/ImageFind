import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/update_coalescing.dart';

void main() {
  test('position bursts publish latest value and detach on cancel', () async {
    var listening = false;
    final source = StreamController<int>.broadcast(
      onListen: () => listening = true,
      onCancel: () => listening = false,
    );
    final values = <int>[];
    final subscription = sampleLatest(
      source.stream,
      const Duration(milliseconds: 250),
    ).listen(values.add);
    for (var i = 0; i < 100; i++) {
      source.add(i);
    }
    await Future<void>.delayed(Duration.zero);
    expect(values, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(values, [99]);
    await subscription.cancel();
    expect(listening, isFalse);
    await source.close();
  });
  test('snapshot equality includes status and errors, not object identity', () {
    expect(
      sameSnapshot(
        {
          'tasks': [
            {'status': 'uploading', 'done': 10},
          ],
        },
        {
          'tasks': [
            {'status': 'uploading', 'done': 10},
          ],
        },
      ),
      isTrue,
    );
    expect(
      sameSnapshot(
        {
          'tasks': [
            {'status': 'uploading', 'done': 10},
          ],
        },
        {
          'tasks': [
            {'status': 'failed', 'done': 10},
          ],
        },
      ),
      isFalse,
    );
  });
}
