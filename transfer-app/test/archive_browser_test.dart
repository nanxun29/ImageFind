import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:imagefind_transfer/src/dual_pane.dart';
import 'package:imagefind_transfer/src/system_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'RAR virtual folders copy to the opposite pane and cannot be cut',
    (tester) async {
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      FlutterSecureStorage.setMockInitialValues({
        'dual_panes::': jsonEncode([
          {'local': true, 'uri': 'content://left', 'label': '本机'},
          {'local': true, 'uri': 'content://right', 'label': '目标'},
        ]),
      });
      const archiveId =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      final folder = {
        'name': 'albums',
        'kind': 'folder',
        'archive_path': 'albums',
      };
      final image = {
        'name': 'photo.heic',
        'kind': 'image',
        'size': 12,
        'archive_path': 'albums/photo.heic',
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('imagefind/saf'), (
            call,
          ) async {
            final args = call.arguments as Map? ?? {};
            if (call.method == 'browseDirectory') {
              return args['uri'] == 'content://left'
                  ? [
                      {
                        'name': '旅行.rar',
                        'kind': 'archive',
                        'uri': 'content://left/package',
                      },
                    ]
                  : [];
            }
            if (call.method == 'archiveOpen')
              return {
                'archive_id': archiveId,
                'can_move': false,
                'encrypted': false,
              };
            if (call.method == 'archiveList')
              return {
                'can_move': false,
                'items': args['path'] == 'albums'
                    ? [image]
                    : [
                        folder,
                        {
                          'name': 'notes.txt',
                          'kind': 'file',
                          'archive_path': 'notes.txt',
                        },
                      ],
              };
            return null;
          });
      Map<String, dynamic>? destination;
      List<Map<String, dynamic>>? selected;
      bool? move;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DualPaneBrowser(
              api: TransferApi(),
              sourceId: '',
              onSetup: () {},
              onDestinationChanged: (_) {},
              onCollectionOperation: (_) async {},
              onTransfer: (rows, target, cutting) async {
                selected = rows;
                destination = target;
                move = cutting;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('旅行.rar'));
      await tester.pumpAndSettle();
      expect(find.text('notes.txt'), findsOneWidget);
      await tester.longPress(find.text('albums'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(find.text('notes.txt'), findsNothing);
      expect(find.textContaining('来源：'), findsOneWidget);
      expect(find.textContaining('目标：目标'), findsOneWidget);
      await tester.tap(find.text('粘贴'));
      await tester.pumpAndSettle();
      expect(selected!.single['archive_path'], 'albums');
      expect(find.text('notes.txt'), findsNothing);
      expect(destination!['uri'], 'content://right');
      expect(move, false);
      await tester.tap(find.byTooltip('切换位置'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pane-location-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('albums'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('photo.heic'));
      await tester.pumpAndSettle();
      final cut = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '剪切'),
      );
      expect(cut.onPressed, isNull);
      final state = tester.state<DualPaneBrowserState>(
        find.byType(DualPaneBrowser),
      );
      expect(state.panes[0].selected, {'albums/photo.heic'});
      expect(state.panes[1].local, true);
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(find.text('notes.txt'), findsNothing);
      expect(find.textContaining('来源：'), findsOneWidget);
      expect(find.textContaining('目标：目标'), findsOneWidget);
      await tester.tap(find.text('粘贴'));
      await tester.pumpAndSettle();
      expect(selected!.single['archive_path'], 'albums/photo.heic');
      expect(destination!['uri'], 'content://right');
      expect((destination!['archive_source'] as Map)['archive_id'], archiveId);
      expect(move, false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
