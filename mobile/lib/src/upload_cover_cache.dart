import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Kept outside staged payloads so handing off a task cannot delete its cover.
class UploadCoverCache {
  static const _channel = MethodChannel('imagefind/thumbnails');
  static String _key(String server, String id) =>
      sha256.convert(utf8.encode('$server|$id')).toString();
  static Future<Directory> _root() async => Directory(
    '${(await getApplicationSupportDirectory()).path}/upload_covers',
  );

  static Future<void> capture(
    String server,
    String taskKey,
    String path,
  ) async {
    if (path.isEmpty || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      final root = await _root();
      final target = File('${root.path}/${_key(server, taskKey)}.jpg');
      if (await target.exists()) return;
      final bytes = await _channel.invokeMethod<Uint8List>('extract', {
        'path': path,
      });
      if (bytes == null || bytes.isEmpty) return;
      await root.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
    } catch (_) {
      /* Cover extraction must never fail an upload. */
    }
  }

  static Future<void> link(
    String server,
    String uploadId,
    String taskKey,
  ) async {
    try {
      final root = await _root();
      await root.create(recursive: true);
      await File(
        '${root.path}/${_key(server, uploadId)}.json',
      ).writeAsString(jsonEncode(taskKey), flush: true);
    } catch (_) {}
  }

  static Future<File?> find(
    String server, {
    String? uploadId,
    String? taskKey,
  }) async {
    try {
      final root = await _root();
      if (uploadId?.isNotEmpty == true) {
        final link = File('${root.path}/${_key(server, uploadId!)}.json');
        if (await link.exists())
          taskKey = jsonDecode(await link.readAsString()) as String;
      }
      if (taskKey?.isNotEmpty != true) return null;
      final file = File('${root.path}/${_key(server, taskKey!)}.jpg');
      return await file.exists() ? file : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> remove(String server, String uploadId) async {
    try {
      final cover = await find(server, uploadId: uploadId);
      if (cover != null) await cover.delete();
      final root = await _root();
      final link = File('${root.path}/${_key(server, uploadId)}.json');
      if (await link.exists()) await link.delete();
    } catch (_) {}
  }
}
