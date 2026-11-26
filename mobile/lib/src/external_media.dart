import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ExternalMedia {
  static const channel = MethodChannel('imagefind/offline_open');
  static Future<void> open(String path, String name) async {
    if (path.isEmpty || !await File(path).exists()) {
      throw PlatformException(code: 'missing', message: '缓存文件已丢失，请联网后重新下载');
    }
    await channel.invokeMethod<void>('open', {'path': path, 'name': name});
  }
}

Future<void> openDownloadedMedia(
  BuildContext context, {
  required String path,
  required String name,
}) async {
  try {
    await ExternalMedia.open(path, name);
  } catch (error) {
    if (!context.mounted) return;
    final message = error is PlatformException
        ? (error.message ?? '无法打开此文件')
        : error is MissingPluginException
        ? '当前平台暂不支持用其他应用打开'
        : '无法读取本机文件，请重新下载后重试';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
