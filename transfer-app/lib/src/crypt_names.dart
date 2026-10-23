import 'dart:convert';
import 'package:flutter/services.dart';

Future<List<String?>> cryptNames(
  Map<String, dynamic> config,
  List<String> names, {
  bool decode = false,
}) async {
  if (config['encoding'] == 'identity') return names;
  final params = config['crypt'] as Map;
  final result = <String?>[];
  for (var start = 0; start < names.length; start += 500) {
    final end = (start + 500).clamp(0, names.length);
    final key = base64Decode(params['name_key_b64'] as String),
        tweak = base64Decode(params['name_tweak_b64'] as String);
    try {
      final batch = await const MethodChannel('imagefind/crypt_names')
          .invokeListMethod<String?>(decode ? 'decode' : 'encode', {
            'key': key,
            'tweak': tweak,
            'names': names.sublist(start, end),
          });
      if (batch == null || batch.length != end - start)
        throw StateError('文件名加密失败');
      result.addAll(batch);
    } finally {
      key.fillRange(0, key.length, 0);
      tweak.fillRange(0, tweak.length, 0);
    }
  }
  return result;
}

Future<String> encodePath(Map<String, dynamic> config, String path) async =>
    (await cryptNames(
      config,
      path.split('/').where((e) => e.isNotEmpty).toList(),
    )).join('/');
int plaintextSize(int encrypted) {
  final body = encrypted - 32;
  if (body <= 16) throw StateError('加密视频长度无效');
  final remainder = body % 65552;
  if (remainder > 0 && remainder <= 16) throw StateError('加密视频末块长度无效');
  return body ~/ 65552 * 65536 + (remainder == 0 ? 0 : remainder - 16);
}
