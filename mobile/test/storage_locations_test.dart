import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/screens/storage_locations.dart';
import 'package:imagefind_mobile/src/state.dart';

class StorageTestApi extends ImageFindApi {
  StorageTestApi() : super(const FlutterSecureStorage());
  Object? submitted;

  @override
  Future<Map<String, dynamic>> getMap(String path, {Map<String, dynamic>? query}) async =>
      path.endsWith('locations') ? {
        'target_root': '',
        'categories': [
          {'id': 'thumbnails', 'label': '缩略图', 'path': '/vol1/VeryLongServerDirectory/ImageFind/data/thumbnails', 'bytes': 100, 'available_bytes': 1000000},
          {'id': 'upload_recovery', 'label': '上传恢复副本', 'path': '/vol1/ImageFind/upload-staging', 'bytes': 100, 'available_bytes': 1000000},
        ],
      } : {'total': 20, 'verified': 3, 'paused': true};

  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    submitted = data;
    return {};
  }
}

void main() {
  testWidgets('server storage controls fit narrow screens and enlarged text', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = StorageTestApi();
    for (final width in [320.0, 390.0, 768.0]) {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(ProviderScope(
        key: ValueKey(width),
        overrides: [apiProvider.overrideWithValue(api)],
        child: MaterialApp(home: MediaQuery(
          data: MediaQueryData(size: Size(width, 1200), textScaler: const TextScaler.linear(2)),
          child: const Scaffold(body: StorageLocationsControls()),
        )),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width');
      await tester.enterText(find.byType(TextField), '/vol2/data');
      await tester.tap(find.text('缩略图'));
      await tester.pump();
      await tester.scrollUntilVisible(find.text('迁移所选数据'), 250, scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first);
      await Scrollable.ensureVisible(tester.element(find.byType(FilledButton).first), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(find.text('迁移所选数据'));
      await tester.pumpAndSettle();
      expect(api.submitted, {'target': '/vol2/data', 'categories': ['thumbnails']});
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
