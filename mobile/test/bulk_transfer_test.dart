import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/transfer_host.dart';
import 'package:imagefind_mobile/src/upload_engine.dart';
import 'upload_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final operation in ['resume', 'cancel']) {
    test(
      'large $operation uses bounded commands and coalesces metadata refresh',
      () async {
        final db = OfflineDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('imagefind/transfers');
        const permissions = MethodChannel('imagefind/transfer_permissions');
        final received = <String>[];
        var queries = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'settings') return <String, dynamic>{};
          if (call.method == 'snapshot') return {'uploads': <Object>[]};
          if (call.method == 'command') {
            final args = call.arguments as Map;
            if (args['action'] == 'queryTasks') {
              queries++;
              return {'items': <Object>[], 'total': 0, 'next': null};
            }
            expect(args['action'], 'bulk');
            final commands = args['commands'] as List;
            expect(
              commands.length,
              lessThanOrEqualTo(operation == 'cancel' ? 16 : 200),
            );
            received.addAll(commands.map((c) => c['key'] as String));
          }
          return null;
        });
        messenger.setMockMethodCallHandler(permissions, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        addTearDown(
          () => messenger.setMockMethodCallHandler(permissions, null),
        );
        final controller = DeviceUploadController(
          FakeUploadApi(),
          db,
          observeLifecycle: false,
          remote: AndroidTransferHost.instance,
        );
        addTearDown(controller.dispose);
        await controller.bulkCommands([
          for (var i = 0; i < 10001; i++)
            {'action': operation, 'kind': 'upload', 'key': 't$i'},
        ]);
        expect(received, hasLength(10001));
        expect(received.toSet(), hasLength(10001));
        expect(received.first, 't0');
        expect(received.last, 't10000');
        expect(
          queries,
          lessThanOrEqualTo(2),
          reason: 'one end-of-batch reload, not one query per task',
        );
      },
    );
  }
}
