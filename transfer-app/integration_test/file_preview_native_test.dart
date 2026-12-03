import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:imagefind_transfer/src/file_preview.dart';
import 'package:imagefind_transfer/src/system_api.dart';
import 'package:imagefind_transfer/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native local image and movie thumbnails survive without a session',
    (tester) async {
      expect(app.backgroundTransferMain, isA<void Function()>());
      final directory = await getTemporaryDirectory();
      final movie = File('${directory.path}/preview-test.mp4');
      if (!await movie.exists()) {
        final client = HttpClient();
        try {
          final response = await (await client.getUrl(
            Uri.parse('http://10.0.2.2:18765/offline-recovery.mp4'),
          )).close();
          await response.pipe(movie.openWrite());
        } finally {
          client.close(force: true);
        }
      }
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 320, 180),
        Paint()..color = Colors.blue,
      );
      final generated = await recorder.endRecording().toImage(320, 180);
      final png = await generated.toByteData(format: ui.ImageByteFormat.png);
      final photo = File('${directory.path}/preview-test.png');
      await photo.writeAsBytes(png!.buffer.asUint8List());
      const channel = MethodChannel('imagefind/file_thumbnails');
      for (final file in [photo, movie]) {
        final bytes = await channel.invokeMethod<List<int>>('extract', {
          'path': file.path,
          'image': file == photo,
        });
        expect(bytes, isNotNull);
        expect(bytes!.length, greaterThan(100));
      }
      final api = TransferApi();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(title: const Text('文件')),
            body: Column(
              children: [
                for (final file in [photo, movie])
                  ListTile(
                    leading: FilePreview(
                      api: api,
                      location: const {'local': true},
                      row: {
                        'uri': file.path,
                        'kind': file == photo ? 'image' : 'video',
                        'size': await file.length(),
                      },
                      fallback: Icons.insert_drive_file_outlined,
                    ),
                    title: Text(file == photo ? '本机照片.png' : '本机视频.mp4'),
                  ),
              ],
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 100 && find.byType(Image).evaluate().length < 2;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      expect(find.byType(Image), findsNWidgets(2));
      final providers = tester
          .widgetList<Image>(find.byType(Image))
          .map((image) => image.image)
          .toList();
      final context = tester.element(find.byType(Scaffold));
      await tester.runAsync(
        () => Future.wait(
          providers.map((provider) => precacheImage(provider, context)),
        ),
      );
      await tester.pump();
      expect(
        tester
            .widgetList<RawImage>(find.byType(RawImage))
            .where((image) => image.image != null)
            .length,
        2,
      );
      expect(tester.takeException(), isNull);
      debugPrint('NATIVE_FILE_PREVIEWS_PASS no_session=true');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
      await tester.pumpWidget(const SizedBox());
      await photo.delete();
      await movie.delete();
    },
  );
}
