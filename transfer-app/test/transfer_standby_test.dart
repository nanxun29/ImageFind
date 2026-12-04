import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/transfer_standby.dart';
import 'package:imagefind_transfer/src/transfer_summary.dart';

void main() {
  const channel = MethodChannel('imagefind/transfer_awake');
  final calls = <String>[];
  var rejectEntry = false;
  setUp(() {
    calls.clear();
    rejectEntry = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (rejectEntry && call.method == 'enterProtection') {
            throw PlatformException(code: 'unavailable');
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> open(
    WidgetTester tester,
    ValueNotifier<Map<String, dynamic>> snapshot,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => TransferStandby(snapshot: snapshot),
              ),
            ),
            child: const Text('进入'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入'));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> snapshot(List<Map<String, dynamic>> rows) => {
    'totalProgress': summarizeTransfers(rows),
    'uploadProgress': summarizeTransfers(rows, kind: 'upload'),
    'downloadProgress': summarizeTransfers(rows, kind: 'download'),
    'active': rows.where((r) => r['status'] == 'downloading').length,
  };

  testWidgets(
    'live summary excludes parents, moves, and does not auto-exit when finished',
    (tester) async {
      final data = ValueNotifier(
        snapshot([
          {'id': 'p', 'kind': 'file', 'status': 'file_waiting'},
          {
            'id': 'a',
            'file_parent': 'p',
            'kind': 'download',
            'status': 'downloading',
            'size': 100,
            'done': 50,
            'speed': 1024,
          },
          {
            'id': 'b',
            'kind': 'upload',
            'status': 'paused',
            'size': 100,
            'done': 50,
            'speed': 9999,
          },
        ]),
      );
      await open(tester, data);
      expect(calls, ['enterProtection']);
      expect(find.text('剩余 2 个文件 · 50%'), findsOneWidget);
      expect(find.text('下载 1 KB/s'), findsOneWidget);
      expect(find.text('上传 0 B/s'), findsOneWidget);
      final initial = tester.getCenter(find.text('下载 1 KB/s'));
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('双击退出'), findsNothing);
      expect(find.text('下载 0 B/s'), findsOneWidget);
      expect(tester.getCenter(find.text('下载 0 B/s')), isNot(initial));
      data.value = snapshot([
        {'id': 'a', 'kind': 'download', 'status': 'completed', 'size': 100},
      ]);
      await tester.pump();
      expect(find.text('传输完成'), findsOneWidget);
      expect(find.text('剩余 0 个文件 · 100%'), findsOneWidget);
      expect(calls, ['enterProtection']);
      await tester.tap(find.text('传输完成'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('传输完成'));
      await tester.pumpAndSettle();
      expect(calls.last, 'exitProtection');
      expect(find.text('进入'), findsOneWidget);
      data.dispose();
    },
  );

  testWidgets(
    'unknown, offline, failed and paused stay in protection; back restores',
    (tester) async {
      final data = ValueNotifier(
        snapshot([
          {'id': 'a', 'kind': 'download', 'status': 'offline'},
        ]),
      );
      await open(tester, data);
      expect(find.text('剩余 1 个文件 · 进度未知'), findsOneWidget);
      expect(find.text('等待联网'), findsOneWidget);
      for (final entry in {'paused': '已暂停', 'failed': '1 个文件失败'}.entries) {
        data.value = snapshot([
          {'id': 'a', 'kind': 'download', 'status': entry.key},
        ]);
        await tester.pump();
        expect(find.text(entry.value), findsOneWidget);
        expect(calls, ['enterProtection']);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls.last, 'exitProtection');
      data.dispose();
    },
  );

  testWidgets(
    'failed native entry returns instead of displaying a false protection screen',
    (tester) async {
      rejectEntry = true;
      final data = ValueNotifier(<String, dynamic>{});
      await open(tester, data);
      expect(find.byType(TransferStandby), findsNothing);
      expect(calls, ['enterProtection', 'exitProtection']);
      data.dispose();
    },
  );

  testWidgets('large text fits narrow portrait and landscape', (tester) async {
    final data = ValueNotifier(<String, dynamic>{});
    for (final size in [const Size(320, 640), const Size(640, 320)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: TransferStandby(snapshot: data),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.binding.setSurfaceSize(null);
    data.dispose();
  });
}
