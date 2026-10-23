import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/upload_cover_cache.dart';
import 'upload_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'cover survives payload deletion, is scoped to server, and can be cleared',
    () async {
      final root = await Directory.systemTemp.createTemp('cover-test');
      addTearDown(() => root.delete(recursive: true));
      useSupportDirectory(root);
      final covers = await Directory('${root.path}/upload_covers').create();
      final hash = sha256.convert(utf8.encode('https://nas|task')).toString();
      final cover = await File(
        '${covers.path}/$hash.jpg',
      ).writeAsBytes([1, 2, 3]);
      final payload = await File(
        '${root.path}/payload.mp4',
      ).writeAsBytes([4, 5, 6]);
      await UploadCoverCache.link('https://nas', 'upload', 'task');
      await payload.delete();
      expect(
        (await UploadCoverCache.find('https://nas', uploadId: 'upload'))?.path,
        cover.path,
      );
      expect(
        await UploadCoverCache.find('https://other', uploadId: 'upload'),
        isNull,
      );
      await UploadCoverCache.remove('https://nas', 'upload');
      expect(
        await UploadCoverCache.find('https://nas', uploadId: 'upload'),
        isNull,
      );
    },
  );
}
