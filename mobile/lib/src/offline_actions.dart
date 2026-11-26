import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'transfer_host.dart';
import 'upload_api.dart';
import 'models.dart';
import 'state.dart';
import 'transfer_services.dart';
import 'widgets.dart';

Future<bool> confirmInsecureEncryptedAccess(
  BuildContext context,
  WidgetRef ref, {
  required bool encrypted,
}) async {
  final root = Uri.tryParse(ref.read(apiProvider).serverRoot ?? '');
  if (!encrypted || root?.scheme != 'http') return true;
  final preferences = await SharedPreferences.getInstance();
  if (preferences.getBool('insecure_encrypted_direct_ack') == true) {
    return true;
  }
  if (!context.mounted) return false;
  final accepted = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      title: const Text('加密直连安全提示'),
      content: const Text(
        '当前 ImageFind 使用 HTTP。播放或下载所需的解密密钥会通过局域网明文传输，请只在可信网络中继续。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('我了解风险，继续'),
        ),
      ],
    ),
  );
  if (accepted == true) {
    await preferences.setBool('insecure_encrypted_direct_ack', true);
    return true;
  }
  return false;
}

Future<bool> downloadOfflineWithFallback(
  BuildContext context,
  WidgetRef ref,
  VideoRecord video,
) async {
  final existing = await ref
      .read(offlineDatabaseProvider)
      .downloadFor(video.id);
  final cached =
      existing?.status == 'completed' &&
      existing != null &&
      await File(existing.localPath).exists();
  if (!context.mounted) return false;
  if (cached) {
    showMessage(context, '此视频已保存到本机，可在离线内容中播放');
    return false;
  }
  final controller = ref.read(offlineDownloadControllerProvider.notifier);
  if (ref.read(offlineDownloadControllerProvider).contains(video.id)) {
    showMessage(context, '正在下载，可在传输中心查看进度');
    return false;
  }
  try {
    if (!await confirmInsecureEncryptedAccess(
      context,
      ref,
      encrypted: video.sourceMode == 'encrypted',
    )) {
      return false;
    }
    final current = video.sourceMode.isEmpty
        ? await ref.read(apiProvider).video(video.id, force: true)
        : video;
    if (!context.mounted) return false;
    if (current.sourceMode == 'encrypted' &&
        video.sourceMode.isEmpty &&
        !await confirmInsecureEncryptedAccess(context, ref, encrypted: true))
      return false;
    await controller.download(current);
    if (context.mounted)
      showMessage(
        context,
        AndroidTransferHost.supported ? '已加入后台下载队列' : '已保存到本机离线内容',
      );
    return true;
  } on UploadPaused {
    return false;
  } catch (error) {
    if (context.mounted)
      showMessage(
        context,
        error is ApiException ? error.message : '下载失败，请在传输中心重试',
        error: true,
      );
    return false;
  }
}
