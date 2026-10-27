import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/server_downloads.dart';

void main() {
  test(
    'route re-entry uses the snapshot, forced failure preserves rows',
    () async {
      var calls = 0;
      var fail = false;
      final controller = ServerDownloadsController(() async {
        calls++;
        if (fail) throw Exception('offline');
        return [
          {'id': 'one', 'status': 'completed'},
        ];
      });
      addTearDown(controller.dispose);
      await controller.refresh();
      await controller.refresh();
      expect(calls, 1);
      expect(controller.state.items.single['id'], 'one');
      fail = true;
      final pending = controller.refresh(force: true);
      expect(controller.state.items.single['id'], 'one');
      await pending;
      expect(controller.state.error, contains('offline'));
      expect(controller.state.items.single['id'], 'one');
    },
  );
  test(
    'deduplicates in-flight reads and ignores results after session disposal',
    () async {
      final result = Completer<List<Map<String, dynamic>>>();
      var calls = 0;
      final controller = ServerDownloadsController(() {
        calls++;
        return result.future;
      });
      final first = controller.refresh();
      final second = controller.refresh(force: true);
      expect(identical(first, second), isTrue);
      controller.dispose();
      result.complete([
        {'id': 'old-server'},
      ]);
      await first;
      expect(calls, 1);
    },
  );
  test(
    'reset isolates new server data from an older in-flight request',
    () async {
      final old = Completer<List<Map<String, dynamic>>>();
      var calls = 0;
      final controller = ServerDownloadsController(() async {
        if (calls++ == 0) return old.future;
        return [
          {'id': 'new-server', 'status': 'completed'},
        ];
      });
      addTearDown(controller.dispose);
      final stale = controller.refresh();
      controller.reset();
      await controller.refresh();
      old.complete([
        {'id': 'old-server'},
      ]);
      await stale;
      expect(controller.state.items.single['id'], 'new-server');
    },
  );
}
