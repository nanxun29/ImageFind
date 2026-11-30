import 'dart:math';
import 'api.dart';
import 'dart:async';
import 'package:flutter/material.dart';

typedef MediaDeletionRequest =
    Future<Map<String, dynamic>> Function(
      String method,
      String path,
      Map<String, dynamic>? data,
    );

Future<bool> showMediaDeletion(
  BuildContext context,
  MediaDeletionRequest request,
  List<Map<String, dynamic>> targets,
) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MediaDeletionDialog(request: request, targets: targets),
    ) ??
    false;

Future<bool> showSystemMediaDeletion(
  BuildContext context,
  ImageFindApi api,
  List<Map<String, dynamic>> targets,
) => showMediaDeletion(
  context,
  (method, path, data) =>
      method == 'GET' ? api.getMap(path) : api.postMap(path, data: data),
  targets,
);

class MediaDeletionDialog extends StatefulWidget {
  const MediaDeletionDialog({
    super.key,
    required this.request,
    required this.targets,
  });
  final MediaDeletionRequest request;
  final List<Map<String, dynamic>> targets;
  @override
  State<MediaDeletionDialog> createState() => _MediaDeletionDialogState();
}

class _MediaDeletionDialogState extends State<MediaDeletionDialog> {
  final requestId =
      '${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 32)}';
  bool deleteVideos = false, deleteSource = false, busy = false;
  String? error, jobId;
  Map<String, dynamic>? preview, result;
  Timer? timer;
  bool get hasGroups => widget.targets.any((t) => t['kind'] != 'video');
  Map<String, dynamic> get options => {
    'targets': widget.targets,
    'delete_videos': deleteVideos,
    'delete_source': deleteSource,
    'request_id': requestId,
  };
  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> check() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final value = await widget.request(
        'POST',
        'media-deletions/preview',
        options,
      );
      if (mounted) setState(() => preview = value);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> execute() async {
    if (preview == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final value = await widget.request('POST', 'media-deletions', {
        ...options,
        'revision': preview!['revision'],
      });
      if (!mounted) return;
      jobId = '${value['job_id']}';
      await poll();
    } catch (e) {
      if (mounted)
        setState(() {
          error = '$e';
          preview = null;
          busy = false;
        });
    }
  }

  Future<void> poll() async {
    try {
      final value = await widget.request('GET', 'media-deletions/$jobId', null);
      if (!mounted) return;
      setState(() {
        result = value;
        busy = !{'completed', 'failed', 'cancelled'}.contains(value['status']);
      });
      if (busy) timer = Timer(const Duration(seconds: 1), poll);
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = '$e';
        });
    }
  }

  Future<void> retry() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.request('POST', 'jobs/$jobId/retry', {});
      await poll();
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = '$e';
        });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: const Text('删除媒体或组织关系'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('已选择 ${widget.targets.length} 项。直接选择的视频会从整个媒体库移除。'),
          if (jobId == null) ...[
            if (hasGroups)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('同时删除合集或分组内的专属视频'),
                subtitle: const Text('默认保留视频；分组子项提升至上层。被其他位置引用的视频始终保留。'),
                value: deleteVideos,
                onChanged: busy
                    ? null
                    : (v) => setState(() {
                        deleteVideos = v == true;
                        preview = null;
                      }),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('将所删视频的源文件同时移入回收站'),
              subtitle: const Text('默认保留源文件；移除媒体记录后，扫描不会自动重新加入。'),
              value: deleteSource,
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                      deleteSource = v == true;
                      preview = null;
                    }),
            ),
            if (preview != null)
              Text(
                '将删除 ${preview!['video_count']} 个视频，处理 ${preview!['organization_count']} 个合集或分组；保护 ${preview!['protected_count']} 个共享视频。',
              ),
          ],
          if (jobId != null)
            Text(
              '删除任务：${result?['status'] ?? '已提交'} · 已完成 ${result?['completed'] ?? 0} 项 · 失败 ${result?['failed'] ?? 0} 项',
            ),
          for (final item in (result?['items'] as List? ?? []))
            if (item['error'] != null)
              Text('${item['name'] ?? item['id']}：${item['error']}'),
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: jobId != null || !busy
              ? () => Navigator.pop(context, jobId != null)
              : null,
          child: Text(
            jobId == null
                ? '取消'
                : busy
                ? '后台继续'
                : '关闭',
          ),
        ),
        if (jobId == null)
          FilledButton(
            onPressed: busy
                ? null
                : preview == null
                ? check
                : execute,
            child: Text(preview == null ? '预览影响范围' : '确认删除'),
          ),
        if (jobId != null && !busy && result?['status'] == 'failed')
          FilledButton(onPressed: retry, child: const Text('重试未完成项')),
        if (jobId != null && !busy && error != null)
          FilledButton(onPressed: poll, child: const Text('刷新结果')),
      ],
    ),
  );
}
