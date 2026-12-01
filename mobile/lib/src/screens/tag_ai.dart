import '../overlay_sheet.dart';
import 'package:flutter/material.dart';
import '../api.dart';
import '../models.dart';
import '../widgets.dart';
import 'video_picker.dart';

class TagAiScreen extends StatefulWidget {
  const TagAiScreen({
    super.key,
    required this.api,
    required this.tag,
    this.initialExamples = false,
  });
  final bool initialExamples;
  final ImageFindApi api;
  final Map<String, dynamic> tag;
  @override
  State<TagAiScreen> createState() => _TagAiScreenState();
}

class _TagAiScreenState extends State<TagAiScreen> {
  final _description = TextEditingController(),
      _terms = TextEditingController();
  bool _enabled = false, _busy = false, _loading = true, _ready = false;
  String _method = 'visual';
  double _threshold = .28, _exampleThreshold = .75;
  List<Map<String, dynamic>> _examples = [], _preview = [], _suggestions = [];
  final _decisions = <String>{};
  String? _error;
  String get _id => '${widget.tag['id']}';
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _description.dispose();
    _terms.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tags = await widget.api.getList('tags');
      final tag = tags.firstWhere((t) => t['id'] == _id);
      _enabled = tag['ai_enabled'] == true || tag['ai_enabled'] == 1;
      _method = '${tag['ai_method'] ?? 'visual'}';
      _description.text = '${tag['ai_description'] ?? ''}';
      _terms.text = (tag['match_terms'] as List? ?? []).join('，');
      _threshold = (tag['ai_threshold'] as num? ?? .28).toDouble();
      _exampleThreshold = (tag['example_threshold'] as num? ?? .75).toDouble();
      _examples = await widget.api.getList('tags/$_id/examples');
      _ready = true;
      await _loadSuggestions();
    } catch (e) {
      _error = '$e';
    }
    if (mounted) {
      setState(() {
        _loading = false;
        if (_ready && widget.initialExamples) {
          _enabled = true;
          _method = 'examples';
        }
      });
      if (_ready && widget.initialExamples) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _run(_addExample);
        });
      }
    }
  }

  Future<void> _loadSuggestions() async {
    final rows = await widget.api.getList(
      'tag-suggestions',
      query: {'status': 'pending', 'limit': 500, 'tag_id': _id},
    );
    _suggestions = rows.where((r) => r['tag_id'] == _id).toList();
    _decisions.removeWhere((id) => !_suggestions.any((r) => r['id'] == id));
  }

  Future<void> _save() async {
    if (_enabled && _method == 'examples' && _examples.isEmpty)
      throw Exception('请先选择示例画面');
    await widget.api.patchMap(
      'tags/$_id',
      data: {
        'ai_enabled': _enabled,
        'ai_method': _method,
        'ai_description': _description.text,
        'ai_threshold': _threshold,
        'example_threshold': _exampleThreshold,
        'match_terms': _terms.text
            .split(RegExp('[,，]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(),
      },
    );
    await widget.api.putMap(
      'tags/$_id/examples',
      data: {
        'frame_ids': _examples.map((f) => f['frame_id'] ?? f['id']).toList(),
      },
    );
    widget.api.catalogMemory.invalidate((key) => key.startsWith('tag'));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addExample() async {
    final chosen = await pickLibraryVideos(context, widget.api, maximum: 1);
    if (chosen == null || chosen.isEmpty || !mounted) return;
    final video = chosen.single;
    final existingVideos = _examples.map((f) => f['video_id']).toSet();
    if (!existingVideos.contains(video.id) && existingVideos.length >= 10)
      throw Exception('最多选择 10 部示例视频');
    final frames = await widget.api.getList(
      'videos/${video.id}/reference-frames',
      query: {'limit': 60, 'offset': 0},
    );
    if (!mounted) return;
    if (frames.isEmpty) {
      final index = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: const Text('没有可用画面索引'),
          content: const Text('可为这部视频建立索引，完成后再选择代表画面。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('建立索引'),
            ),
          ],
        ),
      );
      if (index == true) {
        await widget.api.postMap('videos/${video.id}/reference-frames/index');
        if (mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('索引任务已创建，完成后重新选择视频')));
      }
      return;
    }
    var frameOffset = frames.length;
    var frameMore = frames.length == 60, frameBusy = false;
    String? frameError;
    frames.addAll(
      _examples
          .where(
            (f) =>
                f['video_id'] == video.id &&
                !frames.any((r) => r['id'] == (f['frame_id'] ?? f['id'])),
          )
          .map((f) => {...f, 'id': f['frame_id'] ?? f['id']}),
    );
    final selected = _examples
        .where((f) => f['video_id'] == video.id)
        .map((f) => '${f['frame_id'] ?? f['id']}')
        .toSet();
    final result = await showAppBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showCloseButton: false,
      useSafeArea: true,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => FractionallySizedBox(
          heightFactor: .85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${video.title}：选择最多 3 张代表画面',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(c),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 1.5,
                  ),
                  itemCount: frames.length,
                  itemBuilder: (c, i) {
                    final f = frames[i], id = '${frames[i]['id']}';
                    return InkWell(
                      onTap: () => update(() {
                        if (!selected.remove(id) && selected.length < 3)
                          selected.add(id);
                      }),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: MediaCover(
                              api: widget.api,
                              url: f['thumbnail_url'] as String?,
                            ),
                          ),
                          Align(
                            alignment: Alignment.topRight,
                            child: Checkbox(
                              value: selected.contains(id),
                              onChanged: (_) => update(() {
                                if (!selected.remove(id) && selected.length < 3)
                                  selected.add(id);
                              }),
                            ),
                          ),
                          Align(
                            alignment: Alignment.bottomLeft,
                            child: Text(
                              formatDuration(
                                (f['timestamp_ms'] as num).toInt(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (frameError != null) Text(frameError!),
              if (frameMore)
                TextButton(
                  onPressed: frameBusy
                      ? null
                      : () async {
                          update(() {
                            frameBusy = true;
                            frameError = null;
                          });
                          try {
                            final rows = await widget.api.getList(
                              'videos/${video.id}/reference-frames',
                              query: {'limit': 60, 'offset': frameOffset},
                            );
                            if (!c.mounted) return;
                            update(() {
                              frameOffset += rows.length;
                              frameMore = rows.length == 60;
                              frames.addAll(
                                rows.where(
                                  (f) => !frames.any(
                                    (old) => old['id'] == f['id'],
                                  ),
                                ),
                              );
                            });
                          } catch (e) {
                            if (c.mounted) update(() => frameError = '$e');
                          } finally {
                            if (c.mounted) update(() => frameBusy = false);
                          }
                        },
                  child: Text(frameBusy ? '加载中…' : '加载更多画面'),
                ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(c, selected),
                      child: const Text('使用所选画面'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (result != null && mounted)
      setState(() {
        _examples.removeWhere((f) => f['video_id'] == video.id);
        _examples.addAll(
          frames
              .where((f) => result.contains(f['id']))
              .map(
                (f) => {...f, 'frame_id': f['id'], 'valid': f['valid'] ?? true},
              ),
        );
      });
  }

  Future<void> _analyze({required bool preview}) async {
    await _save();
    if (!mounted) return;
    final videos = await pickLibraryVideos(
      context,
      widget.api,
      maximum: preview ? 100 : 500,
    );
    if (videos == null || videos.isEmpty) return;
    final ids = videos.map((v) => v.id).toList();
    if (preview) {
      final result = await widget.api.postMap(
        'tags/$_id/examples/preview',
        data: {'video_ids': ids},
      );
      _preview = asJsonList(result['results']);
    } else {
      await widget.api.postMap(
        'tag-suggestions/analyze',
        data: {
          'video_ids': ids,
          'tag_ids': [_id],
        },
      );
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已创建分析任务，完成后刷新建议')));
    }
  }

  Future<void> _decide(String action) async {
    await widget.api.postMap(
      'tag-suggestions/decide',
      data: {'suggestion_ids': _decisions.toList(), 'action': action},
    );
    await _loadSuggestions();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        '${widget.tag['name']} · ${widget.initialExamples ? '添加示例视频' : '分类设置'}',
      ),
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator())
        : !_ready
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error ?? '配置加载失败'),
                TextButton(onPressed: _load, child: const Text('重试')),
              ],
            ),
          )
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (widget.initialExamples) const Text('保存后将启用示例画面匹配，替换原识别方式。'),

              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              SwitchListTile(
                title: const Text('启用 AI 建议'),
                value: _enabled,
                onChanged: _busy ? null : (v) => setState(() => _enabled = v),
              ),
              if (_enabled)
                DropdownButtonFormField<String>(
                  initialValue: _method,
                  decoration: const InputDecoration(labelText: '识别方式'),
                  items: const [
                    DropdownMenuItem(value: 'visual', child: Text('画面语义')),
                    DropdownMenuItem(value: 'text', child: Text('关键词')),
                    DropdownMenuItem(value: 'examples', child: Text('示例画面匹配')),
                  ],
                  onChanged: _busy ? null : (v) => setState(() => _method = v!),
                ),
              if (_enabled && _method == 'visual')
                TextField(
                  controller: _description,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: '画面描述'),
                ),
              if (_enabled && _method == 'text')
                TextField(
                  controller: _terms,
                  decoration: const InputDecoration(labelText: '关键词（逗号分隔）'),
                ),
              if (_enabled && _method != 'text')
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('高级设置'),
                  children: [
                    Text(
                      '相似度阈值：${(_method == 'examples' ? _exampleThreshold : _threshold).toStringAsFixed(2)}',
                    ),
                    Slider(
                      min: -1,
                      max: 1,
                      value: _method == 'examples'
                          ? _exampleThreshold
                          : _threshold,
                      onChanged: _busy
                          ? null
                          : (v) => setState(() {
                              if (_enabled && _method == 'examples') {
                                _exampleThreshold = v;
                              } else {
                                _threshold = v;
                              }
                            }),
                    ),
                  ],
                ),
              if (_enabled && _method == 'examples') ...[
                const Text('匹配结果需人工确认'),
                for (final frame in _examples)
                  ListTile(
                    leading: SizedBox(
                      width: 64,
                      child: MediaCover(
                        api: widget.api,
                        url: frame['thumbnail_url'] as String?,
                      ),
                    ),
                    title: Text(
                      formatDuration((frame['timestamp_ms'] as num).toInt()),
                    ),
                    subtitle: frame['valid'] == false
                        ? const Text('示例已失效，请重新选择')
                        : null,
                    trailing: IconButton(
                      tooltip: '移除示例',
                      onPressed: _busy
                          ? null
                          : () => setState(() => _examples.remove(frame)),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                TextButton.icon(
                  onPressed: _busy ? null : () => _run(_addExample),
                  icon: const Icon(Icons.add_photo_alternate),
                  label: const Text('选择示例视频与画面'),
                ),
                OutlinedButton(
                  onPressed: _busy || _examples.isEmpty
                      ? null
                      : () => _run(() => _analyze(preview: true)),
                  child: const Text('选择视频试运行'),
                ),
                for (final r in _preview)
                  ListTile(
                    title: Text(
                      '${r['video_title'] ?? r['video_id']} · ${r['matched'] == true ? '匹配' : '未匹配'}',
                    ),
                    subtitle: Text(
                      r['similarity'] == null
                          ? '无可用匹配或为示例视频'
                          : '相似度 ${(r['similarity'] as num).toStringAsFixed(3)}',
                    ),
                    leading: asJsonList(r['evidence']).isEmpty
                        ? null
                        : SizedBox(
                            width: 64,
                            child: MediaCover(
                              api: widget.api,
                              url:
                                  asJsonList(
                                        r['evidence'],
                                      ).first['thumbnail_url']
                                      as String?,
                            ),
                          ),
                  ),
              ],
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _run(() async {
                        await _save();
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            const SnackBar(content: Text('配置已保存')),
                          );
                      }),
                child: Text(_busy ? '处理中…' : '保存配置'),
              ),
              if (_enabled)
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() => _analyze(preview: false)),
                  child: const Text('选择视频生成建议'),
                ),
              Row(
                children: [
                  const Expanded(child: Text('待确认建议')),
                  TextButton(
                    onPressed: _busy ? null : () => _run(_loadSuggestions),
                    child: const Text('刷新'),
                  ),
                ],
              ),
              for (final r in _suggestions)
                CheckboxListTile(
                  title: Text('${r['video_title']}'),
                  subtitle: Text(
                    '相似度 ${(r['confidence'] as num).toStringAsFixed(3)}',
                  ),
                  secondary: asJsonList(r['evidence']).isEmpty
                      ? null
                      : SizedBox(
                          width: 64,
                          child: MediaCover(
                            api: widget.api,
                            url:
                                asJsonList(r['evidence']).first['thumbnail_url']
                                    as String?,
                          ),
                        ),
                  value: _decisions.contains(r['id']),
                  onChanged: _busy
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            _decisions.add('${r['id']}');
                          } else {
                            _decisions.remove(r['id']);
                          }
                        }),
                ),
              if (_suggestions.isNotEmpty)
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy || _decisions.isEmpty
                          ? null
                          : () => _run(() => _decide('accept')),
                      child: const Text('接受所选'),
                    ),
                    TextButton(
                      onPressed: _busy || _decisions.isEmpty
                          ? null
                          : () => _run(() => _decide('reject')),
                      child: const Text('拒绝所选'),
                    ),
                  ],
                ),
            ],
          ),
  );
}
