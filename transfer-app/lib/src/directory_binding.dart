import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'cloud139.dart';
import 'system_api.dart';
import 'upload_api.dart';

bool retryBinding(Object error) {
  if (error is! DioException) return false;
  final status = error.response?.statusCode;
  if (status == null || {408, 429, 502, 503, 504}.contains(status)) return true;
  final body = error.response?.data;
  if (body is Map && body['retryable'] is bool)
    return body['retryable'] == true;
  // Compatibility with the previous server's pending-proof response.
  return status == 409 &&
      body is Map &&
      '${body['detail']}'.startsWith('尚未发现验证文件');
}

class DirectoryBinding {
  DirectoryBinding(this.api, this.client, this.temp);
  final TransferApi api;
  final Cloud139 client;
  final Directory temp;

  Future<Map<String, dynamic>> bind({
    required String source,
    required String root,
    required String rootName,
    required String libraryName,
    required void Function(String) status,
    Duration timeout = const Duration(seconds: 90),
    Duration interval = const Duration(seconds: 3),
  }) async {
    var pending = await storedMap('transfer_pending_binding');
    final created = DateTime.tryParse('${pending['created_at']}');
    final matches =
        pending['server'] == api.root &&
        pending['source_id'] == source &&
        pending['cloud_root_id'] == root &&
        pending['cloud_account'] == client.account;
    if (!matches ||
        created == null ||
        DateTime.now().difference(created) >= const Duration(hours: 1)) {
      await discard();
      status('正在创建目录验证');
      final challenge = await api.map(
        'direct-transfers/bindings',
        method: 'POST',
        data: {
          'source_id': source,
          'cloud_root_id': root,
          'cloud_account': client.account,
        },
      );
      pending = {
        ...challenge,
        'server': api.root,
        'source_id': source,
        'cloud_root_id': root,
        'cloud_root_name': rootName,
        'cloud_account': client.account,
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'upload': <String, dynamic>{},
      };
      await _save(pending);
    }
    final upload = Map<String, dynamic>.from(pending['upload'] as Map? ?? {});
    pending['upload'] = upload;
    final file = File('${temp.path}/${pending['probe_name']}');
    try {
      if (upload['complete'] != true) {
        status('正在上传目录验证文件');
        await file.writeAsString('${pending['probe_content']}', flush: true);
        await client.upload(
          file,
          root,
          '${pending['probe_name']}',
          sha256.convert(await file.readAsBytes()).toString(),
          upload,
          token: UploadCancellationToken(),
          checkpoint: () => _save(pending),
          progress: (_, _) {},
        );
        await _save(pending);
      }
      final watch = Stopwatch()..start();
      while (true) {
        status('正在等待网盘同步并验证目录…');
        try {
          final proof = await client.child(root, '${pending['probe_name']}');
          if (proof != null) {
            if ('${proof['fileId']}' != '${upload['fileId']}' ||
                num.tryParse('${proof['size']}') !=
                    '${pending['probe_content']}'.length) {
              await discard();
              throw StateError('网盘验证文件名称、目录或大小不符，请重新绑定');
            }
            await api.map(
              'direct-transfers/bindings/${pending['binding_id']}/verify',
              method: 'POST',
            );
            break;
          }
        } catch (error) {
          if (!retryBinding(error)) {
            if (error is DioException && error.response?.statusCode == 409)
              await discard();
            rethrow;
          }
        }
        if (watch.elapsed >= timeout)
          throw StateError('目录尚未同步。请核对网盘目录与服务端目标路径，然后点击“继续验证目录”');
        await Future<void>.delayed(interval);
      }
      final binding = {
        'binding_id': pending['binding_id'],
        'source_id': source,
        'cloud_root_id': root,
        'cloud_root_name': rootName,
        'cloud_account': client.account,
        'name': libraryName,
      };
      await TransferApi.storage.write(
        key: 'transfer_binding',
        value: jsonEncode(binding),
      );
      await discard();
      return binding;
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> _save(Map<String, dynamic> pending) => TransferApi.storage.write(
    key: 'transfer_pending_binding',
    value: jsonEncode(pending),
  );

  Future<void> discard() async {
    final pending = await storedMap('transfer_pending_binding');
    // Never delete a proof through a different account.
    if (pending['cloud_account'] == client.account &&
        pending['upload'] is Map) {
      final id = pending['upload']['fileId'];
      if (id != null) {
        try {
          await client.trash('$id');
        } catch (_) {
          /* Best-effort proof cleanup. */
        }
      }
    }
    await TransferApi.storage.delete(key: 'transfer_pending_binding');
  }
}
