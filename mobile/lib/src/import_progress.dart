import 'dart:async';
import 'package:flutter/material.dart';

/// Cancellation stops discovery/enqueue at the next bounded batch; committed
/// queue rows remain resumable and are never rolled back by dismissing a dialog.
Future<T> withImportProgress<T>(
  BuildContext context,
  Future<T> Function(void Function(String), bool Function()) work,
) async {
  final message = ValueNotifier('正在读取所选内容');
  var cancelled = false;
  final ready = Completer<BuildContext>();
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      if (!ready.isCompleted) ready.complete(dialogContext);
      return PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('加入传输队列'),
          content: ValueListenableBuilder<String>(
            valueListenable: message,
            builder: (_, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 16),
                Text(value),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                message.value = '正在停止，已加入的任务会保留';
              },
              child: const Text('停止添加'),
            ),
          ],
        ),
      );
    },
  );
  final dialogContext = await ready.future;
  try {
    return await work((value) {
      if (!cancelled) message.value = value;
    }, () => cancelled);
  } finally {
    if (dialogContext.mounted) Navigator.of(dialogContext).pop();
    await dialog;
    message.dispose();
  }
}
