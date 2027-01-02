import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_transfer/src/saf_documents.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final cancel in [false, true]) {
    test(
      'folder discovery pulls bounded pages and releases its cursor, cancel=$cancel',
      () async {
        const channel = MethodChannel('imagefind/saf');
        var batches = 0, closed = 0, busy = false, stop = false;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'isSupported') return true;
          if (call.method == 'closeVideoScan') {
            closed++;
            return null;
          }
          expect(call.method, 'listVideoBatch');
          expect(busy, false);
          busy = true;
          await Future<void>.delayed(Duration.zero);
          final count = batches == 2 ? 37 : 200;
          final start = batches * 200;
          batches++;
          busy = false;
          return {
            'scanId': 'scan',
            'done': batches == 3,
            'items': [
              for (var i = 0; i < count; i++)
                {
                  'uri': 'content://media/${start + i}',
                  'name': '${start + i}.mp4',
                  'size': 4,
                  'relativePath': 'folder',
                },
            ],
          };
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final stager = PlatformDocumentStager();
        await stager.resolveSupport();
        final result = await stager.listVideos(
          'content://tree',
          onProgress: (n) {
            if (cancel && n >= 400) stop = true;
          },
          isCancelled: () => stop,
        );
        expect(result.length, cancel ? 0 : 437);
        expect(batches, cancel ? 2 : 3);
        expect(closed, 1);
      },
    );
  }
}
