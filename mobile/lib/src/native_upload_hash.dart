import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'upload_api.dart';

class NativeUploadHasher {
  const NativeUploadHasher({
    this.channel = const MethodChannel('imagefind/saf'),
  });
  final MethodChannel channel;

  Future<String> hash(
    String path, {
    required int size,
    String? cacheKey,
    void Function(double)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final key = cacheKey ?? 'uncached:${DateTime.now().microsecondsSinceEpoch}';
    var keep = false;
    try {
      var status = await channel.invokeMapMethod<String, dynamic>(
        'uploadHashStart',
        {'key': key, 'path': path, 'size': size},
      );
      while (true) {
        if (status == null) throw StateError('文件校验会话已失效，请重试');
        final read = (status['read'] as num).toInt();
        final total = (status['total'] as num).toInt();
        if (total != size || read < 0 || read > total) {
          throw StateError('文件校验计数异常：$read / $total');
        }
        if (status['error'] != null) {
          if (status['errorKind'] == 'read')
            throw FileSystemException('${status['error']}', path);
          throw StateError('文件指纹计算失败：${status['error']}');
        }
        final digest = status['digest'] as String?;
        if (digest != null) {
          if (read != total || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
            throw StateError('文件指纹结果不完整');
          }
          onProgress?.call(1);
          return digest;
        }
        onProgress?.call(total == 0 ? 0 : read / total);
        if (isCancelled?.call() == true) {
          if (cacheKey != null) {
            await channel.invokeMethod<void>('uploadHashPause', {'key': key});
            keep = true;
          }
          throw const UploadPaused();
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        status = await channel.invokeMapMethod<String, dynamic>(
          'uploadHashStatus',
          {'key': key},
        );
      }
    } on PlatformException catch (error) {
      if (error.code == 'hash-read')
        throw FileSystemException(error.message ?? '无法读取文件', path);
      rethrow;
    } finally {
      if (!keep)
        await channel.invokeMethod<void>('uploadHashDispose', {'key': key});
    }
  }

  Future<void> forget(String key) =>
      channel.invokeMethod<void>('uploadHashForget', {'key': key});
}
