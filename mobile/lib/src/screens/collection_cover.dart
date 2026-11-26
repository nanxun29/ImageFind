import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../api.dart';
import '../models.dart';
import '../widgets.dart';

class CollectionCoverScreen extends StatefulWidget {
  const CollectionCoverScreen({
    super.key,
    required this.api,
    required this.collectionId,
    this.groupId,
  });
  final ImageFindApi api;
  final String collectionId;
  final String? groupId;
  @override
  State<CollectionCoverScreen> createState() => _CollectionCoverScreenState();
}

class _CollectionCoverScreenState extends State<CollectionCoverScreen> {
  final _candidates = <Map<String, dynamic>>[];
  Uint8List? _image;
  String? _frameId, _cursor, _error, _candidateError, _jobId;
  bool _busy = false, _loading = false, _more = true;
  String _status = '封面已排队';
  Timer? _timer;
  String get _base => 'collections/${widget.collectionId}/cover';
  Map<String, dynamic> get _query => {'group_id': ?widget.groupId};
  String get _target =>
      '$_base${widget.groupId == null ? '' : '?group_id=${Uri.encodeComponent(widget.groupId!)}'}';

  @override
  void initState() {
    super.initState();
    _load();
    _resume();
  }

  Future<void> _resume() async {
    try {
      final pending = await widget.api.getMap('$_base/pending', query: _query);
      if (!mounted || _busy || _jobId != null) return;
      if (pending['job_id'] != null) {
        setState(() => _jobId = '${pending['job_id']}');
        _schedule();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '无法恢复封面任务：$e');
    }
  }

  Future<void> _load() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _candidateError = null;
    });
    try {
      final page = await widget.api.getMap(
        '$_base/candidates',
        query: {..._query, 'cursor': ?_cursor},
      );
      if (!mounted) return;
      setState(() {
        _candidates.addAll(asJsonList(page['items']));
        _cursor = page['next_cursor'] as String?;
        _more = _cursor != null;
      });
    } catch (e) {
      if (mounted) setState(() => _candidateError = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      );
      if (file == null) return;
      if (file.path == null) throw const ApiException('无法读取图片，请重新选择');
      final source = File(file.path!);
      if (await source.length() > 10 * 1024 * 1024)
        throw const ApiException('封面图片不能超过 10 MB');
      final data = await source.readAsBytes();
      if (mounted)
        setState(() {
          _image = data;
          _frameId = null;
        });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.api.setCollectionCover(
        widget.collectionId,
        groupId: widget.groupId,
        imageBytes: _image,
        frameId: _frameId,
      );
      final id = result['job_id']?.toString();
      if (id == null || id.isEmpty) throw const ApiException('服务器未返回封面任务');
      if (mounted) {
        setState(() => _jobId = id);
        _schedule();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 2), _poll);
  }

  Future<void> _poll() async {
    if (_jobId == null) return;
    try {
      final job = await widget.api.getMap('jobs/$_jobId');
      if (!mounted) return;
      if (job['status'] == 'completed') {
        Navigator.pop(context, true);
        return;
      }
      if (['failed', 'cancelled'].contains(job['status'])) {
        setState(() {
          _jobId = null;
          _error = '封面处理失败：${job['error'] ?? job['message'] ?? '请重试'}';
        });
      } else {
        setState(() {
          _error = null;
          _status = '${job['pause_reason'] ?? job['message'] ?? '正在保存封面'}';
        });
        _schedule();
      }
    } catch (e) {
      if (mounted) setState(() => _error = '无法获取任务状态：$e');
    }
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    try {
      await widget.api.delete(_target);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final locked = _busy || _jobId != null;
    final selected = _candidates
        .where((c) => c['frame_id'] == _frameId)
        .firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('设置层级封面')),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(16),
        child: Row(
          children: [
            TextButton(
              onPressed: locked ? null : _restore,
              child: const Text('恢复默认'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: locked || (_image == null && _frameId == null)
                    ? null
                    : _save,
                child: const Text('保存封面'),
              ),
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_image != null)
            SizedBox(
              height: 220,
              child: Image.memory(
                _image!,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) =>
                    const Center(child: Text('图片无法预览，请重新选择')),
              ),
            ),
          if (selected != null)
            SizedBox(
              height: 220,
              child: MediaCover(
                api: widget.api,
                url: selected['thumbnail_url'] as String?,
                fit: BoxFit.contain,
              ),
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_jobId != null) ...[
            Text(_status),
            const LinearProgressIndicator(),
            if (_error != null)
              TextButton(onPressed: _poll, child: const Text('重新查询任务')),
          ],
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: locked ? null : _pick,
            icon: const Icon(Icons.image_outlined),
            label: const Text('上传封面图片'),
          ),
          const SizedBox(height: 24),
          Text('人物画面', style: Theme.of(context).textTheme.titleMedium),

          const SizedBox(height: 12),
          if (_candidates.isEmpty && !_loading && _candidateError == null)
            const Text('暂无人物画面'),
          ..._candidates.map(
            (candidate) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: SizedBox(
                width: 88,
                height: 60,
                child: MediaCover(
                  api: widget.api,
                  url: candidate['thumbnail_url'] as String?,
                ),
              ),
              title: Text(
                '${candidate['title']}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${formatDuration(candidate['timestamp_ms'] as int)} · ${candidate['person_count']} 人',
              ),
              selected: _frameId == candidate['frame_id'],
              trailing: _frameId == candidate['frame_id']
                  ? const Icon(Icons.check_circle)
                  : null,
              onTap: locked
                  ? null
                  : () => setState(() {
                      _frameId = '${candidate['frame_id']}';
                      _image = null;
                    }),
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_candidateError != null)
            TextButton(
              onPressed: _load,
              child: Text('候选加载失败，重试：$_candidateError'),
            ),
          if (_more && !_loading && _candidateError == null)
            TextButton(onPressed: _load, child: const Text('加载更多人物画面')),
        ],
      ),
    );
  }
}
