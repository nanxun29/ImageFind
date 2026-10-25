import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:imagefind_mobile/src/screens/video_editor.dart';
import 'package:imagefind_mobile/src/screens/core_screens.dart';
import 'package:imagefind_mobile/src/screens/shell.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:imagefind_mobile/src/theme.dart';
import '../../mobile/test/video_details_test.dart' show DetailsApi;

void main() {
  testWidgets('audit native editor and navigation screenshots', (tester) async {
    final font = Platform.environment['IMAGEFIND_TEST_FONT']!;
    await tester.runAsync(() async {
      final loader = FontLoader('AuditChinese')
        ..addFont(Future.value(ByteData.sublistView(await File(font).readAsBytes())));
      await loader.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(await File('/home/nanxunai/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').readAsBytes())));
      await icons.load();
    });
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final width in [390.0, 900.0]) {
      for (final dark in [false, true]) {
        for (final editor in [false, true]) {
          final key = GlobalKey();
          tester.view.physicalSize = Size(width, 844);
          final theme = buildTheme(dark ? Brightness.dark : Brightness.light, TargetPlatform.android);
          await tester.pumpWidget(ProviderScope(
            overrides: [apiProvider.overrideWithValue(DetailsApi())],
            child: RepaintBoundary(key: key, child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme.copyWith(textTheme: theme.textTheme.apply(fontFamily: 'AuditChinese'), appBarTheme: theme.appBarTheme.copyWith(titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(fontFamily: 'AuditChinese'))),
              builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(editor ? 2 : 1)), child: child!),
              home: editor ? const VideoEditorScreen(videoId: 'video') : const AppShell.preview(index: 1, child: SearchScreen()),
            )),
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final image = await (key.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage();
            final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('../docs/audit-20261023/screenshots/app-${editor ? 'editor-2x' : 'search'}-${width.toInt()}-${dark ? 'dark' : 'light'}.png').writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
          await tester.pumpWidget(const SizedBox());
        }
      }
    }
  });
}
