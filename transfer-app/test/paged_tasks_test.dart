import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/app.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/worker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('paged UI selects every matching task and resyncs version gaps', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = QueueStore(sqlite3.openInMemory());
    addTearDown(store.close);
    for (var i = 0; i < 205; i++) {
      store.put({
        'id': 't$i',
        'kind': 'local',
        'status': 'queued',
        'name': 'file-$i.mp4',
        'size': 1000,
        'done': 0,
      });
    }
    final worker = TransferWorker(store);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('imagefind/transfers');
    var queries = 0;
    List<dynamic>? resumed;
    List<Map<String, dynamic>> first = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'settings') return <String, dynamic>{};
      if (call.method == 'snapshot')
        return {
          'epoch': worker.taskEpoch,
          'revision': store.revision,
          'structureRevision': store.structureRevision,
        };
      if (call.method == 'command') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        if (args['action'] == 'queryTasks') {
          queries++;
          final result = worker.queryTasks(args);
          if (result['items'] is List) {
            expect((result['items'] as List).length, lessThanOrEqualTo(100));
            first = (result['items'] as List)
                .map((r) => Map<String, dynamic>.from(r as Map))
                .toList();
          }
          return result;
        }
        if (args['action'] == 'resumeAll') {
          resumed = args['keys'] as List;
          return {'resumed': resumed!.length};
        }
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const TransferApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('传输').last);
    await tester.pumpAndSettle();
    expect(find.text('205 项任务'), findsOneWidget);
    final initialQueries = queries;
    Future<void> progress(Map<String, dynamic> value) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('progress', value),
        ),
        (_) {},
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
    }

    await progress({
      'epoch': worker.taskEpoch,
      'fromRevision': store.revision,
      'revision': store.revision + 1,
      'structureRevision': store.structureRevision,
      'updates': [
        {...first.first, 'done': 512},
      ],
    });
    expect(
      queries,
      initialQueries,
      reason: 'byte progress must only update its row',
    );
    await progress({
      'epoch': worker.taskEpoch,
      'fromRevision': store.revision + 9,
      'revision': store.revision + 10,
      'structureRevision': store.structureRevision,
      'updates': <Object>[],
    });
    expect(
      queries,
      greaterThan(initialQueries),
      reason: 'a revision gap must reload the current page',
    );
    await tester.longPress(find.textContaining('file-').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 205 项'), findsOneWidget);
    // Pause every row in the store; a delta invalidation refreshes the page.
    store.transaction(() {
      for (var i = 0; i < 205; i++) {
        store.put({...store.get('t$i')!, 'status': 'paused'});
      }
    });
    await progress({
      'epoch': worker.taskEpoch,
      'fromRevision': 0,
      'revision': store.revision,
      'structureRevision': store.structureRevision,
      'invalidate': true,
    });
    await tester.tap(find.byTooltip('继续所选'));
    await tester.pumpAndSettle();
    expect(resumed, hasLength(205));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
