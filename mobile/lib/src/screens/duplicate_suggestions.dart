import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../api.dart';
import '../models.dart';
import '../state.dart';
import '../video_actions.dart';
import '../widgets.dart';

class DuplicateSuggestionsScreen extends ConsumerStatefulWidget {
  const DuplicateSuggestionsScreen({super.key});
  @override
  ConsumerState<DuplicateSuggestionsScreen> createState() =>
      _DuplicateSuggestionsState();
}

class _DuplicateSuggestionsState
    extends ConsumerState<DuplicateSuggestionsScreen> {
  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic>? _run;
  String? _cursor, _error;
  bool _loading = true, _busy = false, _ignored = false, _fetching = false;
  Timer? _poll;
  int _generation = 0;
  bool get _active => {'queued', 'running'}.contains(_run?['status']);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (_fetching) return;
    _fetching = true;
    final generation = _generation;
    _poll?.cancel();
    try {
      final data = await ref
          .read(apiProvider)
          .getMap(
            'duplicate-suggestions',
            query: {
              'status': _ignored ? 'ignored' : 'pending',
              if (more && _cursor != null) 'after': _cursor,
            },
          );
      if (!mounted || generation != _generation) return;
      setState(() {
        final next = asJsonList(data['items']);
        _items = more
            ? [
                ..._items,
                ...next.where(
                  (v) => !_items.any((old) => old['id'] == v['id']),
                ),
              ]
            : next;
        _cursor = data['next_cursor'] as String?;
        _run = data['run'] is Map ? asJsonMap(data['run']) : null;
        _error = null;
      });
    } catch (error) {
      if (mounted && generation == _generation)
        setState(() => _error = '$error');
    } finally {
      _fetching = false;
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        if (_active)
          _poll = Timer(const Duration(seconds: 3), () => unawaited(_load()));
      }
    }
  }

  Future<void> _action(
    Future<void> Function(ImageFindApi) work,
    String message,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work(ref.read(apiProvider));
      if (mounted) {
        showMessage(context, message);
        await _load();
      }
    } catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(
    Map<String, dynamic> item,
    Map<String, dynamic> video,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('将“${video['title']}”移入回收站？'),
        content: Text(
          '${item['kind'] == 'overlap' ? '这只是部分片段重叠，删除会移走整个视频。请先播放对比。' : '请先核对双方内容。'}确认后源文件移入回收站，并清理该视频索引。另一个视频保持保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认移入回收站'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _action((api) async {
      await api.delete(
        'videos/${Uri.encodeComponent('${video['id']}')}?expected_fingerprint=${Uri.encodeComponent('${video['fingerprint']}')}',
      );
      if (mounted) refreshVideoSurfaces(ref);
    }, '视频已移入回收站');
  }

  Widget _video(Map<String, dynamic> item, String side) {
    final video = asJsonMap(item[side]), evidence = asJsonMap(item['evidence']);
    final start = (evidence['${side}_start_ms'] as num?)?.toInt() ?? 0;
    final end = (evidence['${side}_end_ms'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: MediaCover(
              api: ref.read(apiProvider),
              url: video['thumbnail_url']?.toString(),
              fit: BoxFit.contain,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '${video['title']}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text(
            '${video['source_name']} · ${formatDuration((video['duration_ms'] as num?)?.toInt() ?? 0)} · ${video['width']}×${video['height']} · ${(((video['size_bytes'] as num?) ?? 0) / 1024 / 1024).toStringAsFixed(1)} MB',
          ),
          if (item['kind'] != 'exact')
            Text(
              '匹配片段 ${formatDuration(start)}–${formatDuration(end)} · ${evidence['matched_frames']} 个画面',
            ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => context.push(
                  '/player/${Uri.encodeComponent('${video['id']}')}?t=$start',
                ),
                icon: const Icon(Icons.play_arrow),
                label: const Text('播放对比'),
              ),
              TextButton(
                onPressed: _busy || item['stale'] == true
                    ? null
                    : () => _remove(item, video),
                child: const Text('移入回收站'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final stats = asJsonMap(_run?['stats']);
    return Scaffold(
      appBar: AppBar(title: const Text('重复内容建议')),
      body: RefreshIndicator(
        onRefresh: () => _load(),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            96 + MediaQuery.viewPaddingOf(context).bottom,
          ),
          children: [
            const Text('手动检查本地缩略图和已有识别特征。结果供你对比决定，不会自动删除文件。'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy || _active
                      ? null
                      : () => _action((api) async {
                          await api.postMap('duplicate-suggestions/analyze');
                        }, '检查任务已提交'),
                  child: const Text('检查重复内容'),
                ),
                if (_active)
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _action((api) async {
                            await api.postMap('jobs/${_run!['id']}/cancel');
                          }, '已请求取消检查'),
                    child: const Text('取消检查'),
                  ),
                TextButton(
                  onPressed: _fetching || _busy
                      ? null
                      : () {
                          setState(() => _ignored = !_ignored);
                          unawaited(_load());
                        },
                  child: Text(_ignored ? '查看待处理' : '查看已忽略'),
                ),
              ],
            ),
            if (_loading) const LinearProgressIndicator(),
            if (_run != null) ...[
              const SizedBox(height: 12),
              Text('${_run!['message'] ?? _run!['status']}'),
              if (_active)
                LinearProgressIndicator(
                  value: (_run!['progress'] as num?)?.toDouble(),
                ),
              if (_run!['error'] != null)
                Text(
                  '${_run!['error']}',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              Text(
                '已检查 ${stats['indexed_videos'] ?? 0} / ${stats['total_videos'] ?? 0} 个视频的有效画面序列。短片、静态画面或缺失索引不能据此排除重复。',
              ),
              if (stats['frame_budget_exhausted'] == true ||
                  ((stats['candidate_limit_hits'] as num?) ?? 0) > 0 ||
                  ((stats['common_buckets_skipped'] as num?) ?? 0) > 0)
                const Text('部分特征过于常见或达到检查预算，本次结果不覆盖全部候选。'),
            ],
            if (_error != null) ...[
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              TextButton(onPressed: () => _load(), child: const Text('重试')),
            ],
            if (!_loading && !_active && _items.isEmpty && _error == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  _run == null ? '点击“检查重复内容”开始' : '当前没有可展示的建议。索引完成后可手动重新检查。',
                ),
              ),
            for (final item in _items) ...[
              const Divider(height: 32),
              Text(
                {
                      'exact': '已核验文件相同',
                      'full': '疑似整片重复',
                      'overlap': '部分片段重叠',
                    }[item['kind']] ??
                    '重复建议',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (item['stale'] == true) const Text('视频已变化，请重新检查后再决定是否删除。'),
              LayoutBuilder(
                builder: (context, box) => box.maxWidth >= 640
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _video(item, 'left')),
                          const SizedBox(width: 24),
                          Expanded(child: _video(item, 'right')),
                        ],
                      )
                    : Column(
                        children: [_video(item, 'left'), _video(item, 'right')],
                      ),
              ),
              if (!_ignored)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _busy
                        ? null
                        : () => _action((api) async {
                            await api.postMap(
                              'duplicate-suggestions/${item['id']}/dismiss',
                            );
                          }, '已忽略这条建议'),
                    child: const Text('忽略此建议'),
                  ),
                ),
            ],
            if (_cursor != null)
              OutlinedButton(
                onPressed: _fetching ? null : () => _load(more: true),
                child: const Text('加载更多'),
              ),
          ],
        ),
      ),
    );
  }
}
