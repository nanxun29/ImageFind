import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/backup_download.dart';

class BackupApi extends ImageFindApi {
  BackupApi() : super(const FlutterSecureStorage());
  int calls = 0;
  bool fail = false, slow = false;
  final paths = <String>[];
  CancelToken? token;
  @override
  Future<void> downloadBackupToFile(
    String exportId,
    String path, {
    required CancelToken cancelToken,
    void Function(int, int)? onProgress,
  }) async {
    calls++;
    paths.add(path);
    token = cancelToken;
    final sink = File(path).openWrite();
    sink.add(List.filled(64 * 1024, 42));
    await sink.flush();
    await sink.close();
    onProgress?.call(64 * 1024, 128 * 1024);
    if (slow) {
      await cancelToken.whenCancel;
      throw const ApiException('cancelled');
    }
    if (fail) throw const ApiException('download failed');
  }
}

Future<void> settleIo(WidgetTester tester) async {
  // Disk futures advance outside the fake clock; don't wait for an intentionally
  // indeterminate progress indicator to stop animating.
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> open(
  WidgetTester tester,
  BackupApi api,
  Directory root,
  Future<String?> Function(String, String) save,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog<bool>(
              context: context,
              builder: (_) => BackupDownloadDialog(
                api: api,
                record: const {'id': 'b', 'filename': 'backup.ifbackup'},
                save: save,
                temporaryDirectory: () async => root,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await settleIo(tester);
}

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-test-');
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  testWidgets(
    'save receives a disk file and temporary data is removed afterward',
    (tester) async {
      final api = BackupApi();
      final save = Completer<String?>();
      var exported = '';
      await open(tester, api, root, (path, name) async {
        expect(name, 'backup.ifbackup');
        expect(await File(path).length(), 64 * 1024);
        exported = path;
        return save.future;
      });
      expect(exported, isNotEmpty);
      expect(find.text('选择保存位置…'), findsOneWidget);
      save.complete('content://saved/backup');
      await settleIo(tester);
      expect(find.byType(BackupDownloadDialog), findsNothing);
      expect(root.listSync(), isEmpty);
    },
  );

  testWidgets('failed download retries and clears each partial file', (
    tester,
  ) async {
    final api = BackupApi()..fail = true;
    await open(tester, api, root, (_, _) async => 'saved');
    expect(find.textContaining('download failed'), findsOneWidget);
    expect(root.listSync(), isEmpty);
    api.fail = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await settleIo(tester);
    expect(api.calls, 2);
    expect(find.byType(BackupDownloadDialog), findsNothing);
    expect(root.listSync(), isEmpty);
  });

  testWidgets('cancel aborts active transfer and removes the partial file', (
    tester,
  ) async {
    final api = BackupApi()..slow = true;
    var saved = false;
    await open(tester, api, root, (_, _) async {
      saved = true;
      return 'saved';
    });
    expect(find.text('已下载 50%'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settleIo(tester);
    expect(api.token!.isCancelled, isTrue);
    expect(saved, isFalse);
    expect(root.listSync(), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
