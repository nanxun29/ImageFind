import 'dart:io';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../api.dart';
import '../widgets.dart';

/// Exports from disk; backup payloads never cross a method channel as bytes.
Future<String?> saveBackupDocument(String path, String filename) async {
  if (Platform.isAndroid || Platform.isIOS) {
    return const MethodChannel('imagefind/saf').invokeMethod<String>(
      'saveDocument',
      {'path': path, 'filename': filename},
    );
  }
  final directory = await FilePicker.getDirectoryPath(dialogTitle: '保存备份');
  if (directory == null) return null;
  var destination = File('$directory/$filename');
  // Preserve an existing backup rather than silently replacing it.
  var suffix = 1;
  while (await destination.exists()) {
    destination = File('$directory/$suffix-$filename');
    suffix++;
  }
  await File(path).copy(destination.path);
  return destination.path;
}

Future<void> showBackupDownload(
  BuildContext context,
  ImageFindApi api,
  Map<String, dynamic> record,
) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BackupDownloadDialog(api: api, record: record),
  );
  if (saved == true && context.mounted) showMessage(context, '备份已保存');
}

class BackupDownloadDialog extends StatefulWidget {
  const BackupDownloadDialog({
    super.key,
    required this.api,
    required this.record,
    this.save = saveBackupDocument,
    this.temporaryDirectory = getTemporaryDirectory,
  });
  final Future<Directory> Function() temporaryDirectory;
  final ImageFindApi api;
  final Map<String, dynamic> record;
  final Future<String?> Function(String path, String filename) save;
  @override
  State<BackupDownloadDialog> createState() => _BackupDownloadDialogState();
}

class _BackupDownloadDialogState extends State<BackupDownloadDialog> {
  CancelToken? _token;
  int _received = 0, _total = 0;
  bool _saving = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _download();
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  Future<void> _download() async {
    final token = CancelToken();
    _token = token;
    setState(() {
      _error = null;
      _received = 0;
      _total = 0;
      _saving = false;
    });
    Directory? temporary;
    try {
      temporary = await (await widget.temporaryDirectory()).createTemp(
        'imagefind-backup-',
      );
      final filename =
          '${widget.record['filename'] ?? '${widget.record['id']}.ifbackup'}'
              .split(RegExp(r'[/\\]'))
              .last;
      final path =
          '${temporary.path}/${filename.isEmpty ? 'backup.ifbackup' : filename}';
      if (!mounted || token.isCancelled) return;
      await widget.api.downloadBackupToFile(
        '${widget.record['id']}',
        path,
        cancelToken: token,
        onProgress: (received, total) {
          if (mounted)
            setState(() {
              _received = received;
              _total = total;
            });
        },
      );
      if (!mounted || token.isCancelled) return;
      setState(() => _saving = true);
      final saved = await widget.save(path, File(path).uri.pathSegments.last);
      if (mounted) {
        setState(() => _saving = false);
        Navigator.pop(context, saved != null);
      }
    } catch (error) {
      if (mounted && !token.isCancelled)
        setState(() {
          _saving = false;
          _error = '$error';
        });
    } finally {
      try {
        if (temporary != null && await temporary.exists())
          await temporary.delete(recursive: true);
      } on FileSystemException {
        /* The OS may have already reclaimed the temporary file. */
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      title: const Text('下载备份'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else ...[
            LinearProgressIndicator(
              value: _saving
                  ? null
                  : _total > 0
                  ? _received / _total
                  : null,
            ),
            const SizedBox(height: 12),
            Text(
              _saving
                  ? '选择保存位置…'
                  : _total > 0
                  ? '已下载 ${(_received / _total * 100).toStringAsFixed(0)}%'
                  : '已下载 $_received 字节',
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving
              ? null
              : () {
                  _token?.cancel();
                  Navigator.pop(context, false);
                },
          child: const Text('取消'),
        ),
        if (_error != null)
          FilledButton(onPressed: _download, child: const Text('重试')),
      ],
    ),
  );
}
