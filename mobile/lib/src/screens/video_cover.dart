import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api.dart';
import '../state.dart';
import '../models.dart';
import '../widgets.dart';

class VideoCoverScreen extends ConsumerStatefulWidget {
  const VideoCoverScreen({
    super.key,
    required this.videoId,
    required this.timestampMs,
  });
  final String videoId;
  final int timestampMs;
  @override
  ConsumerState<VideoCoverScreen> createState() => _VideoCoverScreenState();
}

class _VideoCoverScreenState extends ConsumerState<VideoCoverScreen> {
  Uint8List? preview;
  String? imagePath, error, jobId;
  bool busy = false, waiting = false;
  Timer? poll;
  List<Map<String, dynamic>> candidates = [];
  int? afterMs = -1;
  String? frameId, candidateError;
  String status = '封面已排队';
  bool loadingCandidates = false;

  @override
  void initState() {
    super.initState();
    _loadCandidates();
    _resumePending();
  }

  Future<void> _resumePending() async {
    try {
      final pending = await ref
          .read(apiProvider)
          .getMap('videos/${widget.videoId}/cover/pending');
      if (!mounted ||
          busy ||
          waiting ||
          jobId != null ||
          pending['job_id'] == null)
        return;
      setState(() {
        jobId = pending['job_id'].toString();
        waiting = true;
        status = pending['pause_reason']?.toString() ?? '封面已排队';
      });
      _schedulePoll();
    } catch (e) {
      if (mounted) setState(() => error = '无法恢复封面任务状态：$e');
    }
  }

  Future<void> _loadCandidates() async {
    if (loadingCandidates || afterMs == null) return;
    setState(() {
      loadingCandidates = true;
      candidateError = null;
    });
    try {
      final result = await ref
          .read(apiProvider)
          .getMap(
            'videos/${widget.videoId}/cover/candidates',
            query: {'after_ms': afterMs},
          );
      if (mounted)
        setState(() {
          candidates.addAll(asJsonList(result['items']));
          afterMs = result['next_after_ms'] as int?;
        });
    } catch (e) {
      if (mounted) setState(() => candidateError = '$e');
    } finally {
      if (mounted) setState(() => loadingCandidates = false);
    }
  }

  Future<void> _prepare({bool pick = false}) async {
    if (busy || waiting) return;
    setState(() {
      busy = true;
      error = null;
      preview = null;
      imagePath = null;
      frameId = null;
    });
    try {
      Uint8List? bytes;
      String? path;
      if (pick) {
        final selected = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        );
        if (selected == null) return;
        path = selected.path;
        if (path == null) throw const ApiException('无法读取图片，请重新选择');
        final file = File(path);
        if (await file.length() > 10 * 1024 * 1024)
          throw const ApiException('封面图片不能超过 10 MB');
        bytes = await file.readAsBytes();
      } else {
        bytes = await ref
            .read(apiProvider)
            .previewVideoCover(widget.videoId, widget.timestampMs);
      }
      if (mounted)
        setState(() {
          preview = bytes;
          imagePath = path;
        });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _submit() async {
    if (busy || waiting || (preview == null && frameId == null)) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await ref
          .read(apiProvider)
          .setVideoCover(
            widget.videoId,
            imageBytes: frameId == null ? preview : null,
            frameId: frameId,
          );
      if (!mounted) return;
      jobId = result['job_id']?.toString();
      if (jobId == null || jobId!.isEmpty)
        throw const ApiException('服务器未返回封面任务，请刷新视频详情确认');
      setState(() => waiting = true);
      _schedulePoll();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _schedulePoll() {
    poll?.cancel();
    poll = Timer(const Duration(seconds: 2), _checkJob);
  }

  Future<void> _checkJob() async {
    if (!mounted || jobId == null) return;
    setState(() => error = null);
    try {
      final job = await ref.read(apiProvider).getMap('jobs/$jobId');
      if (!mounted) return;
      if (job['status'] == 'completed') {
        showMessage(context, '封面已保存');
        Navigator.pop(context, true);
        return;
      }
      if (job['status'] == 'failed' || job['status'] == 'cancelled') {
        setState(() {
          waiting = false;
          jobId = null;
          error = '封面处理失败：${job['error'] ?? job['message'] ?? '请重试'}';
        });
      } else {
        setState(
          () => status =
              job['pause_reason']?.toString() ??
              (job['status'] == 'queued'
                  ? '封面已排队，等待保存'
                  : job['message']?.toString() ?? '正在保存封面'),
        );
        _schedulePoll();
      }
    } catch (e) {
      if (mounted) setState(() => error = '无法获取处理状态：$e');
    }
  }

  Future<void> _restore() async {
    if (busy || waiting) return;
    setState(() => busy = true);
    try {
      await ref.read(apiProvider).delete('videos/${widget.videoId}/cover');
      if (mounted) {
        showMessage(context, '已恢复默认封面');
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('设置封面')),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(
        children: [
          TextButton(
            onPressed: busy || waiting ? null : _restore,
            child: const Text('恢复默认'),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              onPressed: busy || waiting || (preview == null && frameId == null)
                  ? null
                  : _submit,
              child: const Text('保存封面'),
            ),
          ),
        ],
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SizedBox(height: 12),
        if (frameId != null)
          SizedBox(
            height: 240,
            child: MediaCover(
              fit: BoxFit.contain,
              api: ref.read(apiProvider),
              url: candidates
                  .firstWhere((c) => c['frame_id'] == frameId)['thumbnail_url']
                  ?.toString(),
            ),
          ),
        if (preview != null)
          SizedBox(
            height: 240,
            child: Image.memory(
              preview!,
              fit: BoxFit.contain,
              cacheWidth: 1024,
              errorBuilder: (_, _, _) =>
                  const Center(child: Text('图片无法预览，请重新选择')),
            ),
          ),
        if (busy)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (waiting) ...[
          Text(status),
          if (error != null)
            TextButton(onPressed: _checkJob, child: const Text('刷新处理状态'))
          else
            const LinearProgressIndicator(),
        ] else ...[
          const SizedBox(height: 24),
          const Text('人物时间点'),
          const SizedBox(height: 12),
          if (candidateError != null)
            TextButton(
              onPressed: _loadCandidates,
              child: Text('加载失败，重试：$candidateError'),
            ),
          if (candidates.isEmpty &&
              !loadingCandidates &&
              candidateError == null)
            const Text('暂无人物画面'),
          if (candidates.isNotEmpty)
            SizedBox(
              height: 126,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: candidates.length,
                itemBuilder: (_, index) {
                  final candidate = candidates[index];
                  return SizedBox(
                    width: 162,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: InkWell(
                        onTap: busy
                            ? null
                            : () => setState(() {
                                frameId = candidate['frame_id'].toString();
                                preview = null;
                                imagePath = null;
                              }),
                        child: Column(
                          children: [
                            SizedBox(
                              height: 80,
                              child: MediaCover(
                                fit: BoxFit.contain,
                                api: ref.read(apiProvider),
                                url: candidate['thumbnail_url']?.toString(),
                              ),
                            ),
                            Text(
                              '${formatDuration(candidate['timestamp_ms'] as int)} · ${candidate['person_count']} 人',
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          if (loadingCandidates) const LinearProgressIndicator(),
          if (afterMs != null && !loadingCandidates)
            TextButton(
              onPressed: _loadCandidates,
              child: const Text('加载更多人物画面'),
            ),

          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: busy ? null : () => _prepare(),
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('预览当前画面'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: busy ? null : () => _prepare(pick: true),
            icon: const Icon(Icons.image_outlined),
            label: const Text('选择封面图片'),
          ),
        ],
      ],
    ),
  );
}

class DeleteVideoDialog extends ConsumerStatefulWidget {
  const DeleteVideoDialog({
    super.key,
    required this.videoId,
    required this.title,
  });
  final String videoId, title;
  @override
  ConsumerState<DeleteVideoDialog> createState() => _DeleteVideoDialogState();
}

class _DeleteVideoDialogState extends ConsumerState<DeleteVideoDialog> {
  bool deleteSource = true, busy = false;
  String? error;
  Future<void> _delete() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref
          .read(apiProvider)
          .delete('videos/${widget.videoId}?delete_source=$deleteSource');
      if (mounted) {
        showMessage(context, '视频删除操作已完成');
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      title: const Text('删除视频？'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            const SizedBox(height: 12),
            const Text('将删除媒体库记录、识别结果和收藏时刻。本机离线缓存保留。'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: deleteSource,
              onChanged: busy
                  ? null
                  : (value) => setState(() => deleteSource = value!),
              title: const Text('同时将服务器源文件移入回收站'),
            ),
            if (!deleteSource) const Text('保留源文件，并从媒体库隐藏该视频。'),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: busy ? null : _delete,
          child: Text(busy ? '删除中…' : '删除'),
        ),
      ],
    ),
  );
}
