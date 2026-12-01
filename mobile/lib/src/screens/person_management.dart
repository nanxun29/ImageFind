import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets.dart';
import '../api.dart';
import '../models.dart';

class PersonManagementScreen extends StatefulWidget {
  const PersonManagementScreen({
    super.key,
    required this.api,
    required this.personId,
    required this.name,
  });
  final ImageFindApi api;
  final String personId, name;
  @override
  State<PersonManagementScreen> createState() => _PersonManagementScreenState();
}

class _PersonManagementScreenState extends State<PersonManagementScreen> {
  late final _name = TextEditingController(text: widget.name);
  final _search = TextEditingController(), _splitName = TextEditingController();
  final _selected = <String, Map<String, dynamic>>{},
      _facesSelected = <String>{};
  List<Map<String, dynamic>> _people = [], _faces = [];
  late String _target = widget.personId;
  String? _next, _error;
  bool _mergeOpen = false, _splitOpen = false;
  bool _busy = false,
      _loading = true,
      _ready = false,
      _hidden = false,
      _faceBusy = false,
      _faceMore = true;
  int _generation = 0;
  Timer? _debounce;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _search.dispose();
    _splitName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await widget.api.getMap('people/${widget.personId}');
      if (!mounted) return;
      setState(() {
        _hidden = data['hidden'] == true || data['hidden'] == 1;
        _ready = true;
        _error = null;
      });
      await Future.wait([_loadPeople(), _loadFaces(reset: true)]);
    } catch (error) {
      if (mounted)
        setState(() {
          _error = '无法加载人物管理，请检查连接后重试：$error';
          _loading = false;
        });
    }
  }

  Future<void> _loadPeople({bool append = false}) async {
    final ticket = ++_generation;
    setState(() => _loading = true);
    try {
      final data = await widget.api.getMap(
        'people/page',
        query: {
          'limit': 30,
          'q': _search.text,
          if (append && _next != null) 'cursor': _next,
        },
      );
      if (!mounted || ticket != _generation) return;
      final rows = asJsonList(
        data['items'],
      ).where((p) => p['id'] != widget.personId).toList();
      setState(() {
        _people = append
            ? [
                ..._people,
                ...rows.where((p) => !_people.any((o) => o['id'] == p['id'])),
              ]
            : rows;
        _next = data['next_cursor'] as String?;
      });
    } catch (error) {
      if (mounted && ticket == _generation) setState(() => _error = '$error');
    } finally {
      if (mounted && ticket == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _loadFaces({bool reset = false}) async {
    if (_faceBusy) return;
    setState(() => _faceBusy = true);
    try {
      final rows = await widget.api.getList(
        'people/${widget.personId}/faces',
        query: {'limit': 60, 'offset': reset ? 0 : _faces.length},
      );
      if (mounted)
        setState(() {
          _faces = reset
              ? rows
              : [
                  ..._faces,
                  ...rows.where((r) => !_faces.any((f) => f['id'] == r['id'])),
                ];
          _faceMore = rows.length == 60;
        });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _faceBusy = false);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;
  void _finish(String id) {
    widget.api.catalogMemory.invalidate(
      (key) => !key.startsWith('preferences?'),
    );
    if (mounted) {
      showMessage(context, '人物调整已保存');
      Navigator.pop(context, id);
    }
  }

  Future<void> _merge() async {
    final choices = <String, Map<String, dynamic>>{
      widget.personId: {'id': widget.personId, 'name': widget.name},
      ..._selected,
    };
    if (!await _confirm(
      '确认合并人物',
      '保留“${choices[_target]?['name']}”，将 ${choices.length - 1} 个重复人物的人脸和演员关联归入此人物，并记住本次纠正。',
    ))
      return;
    if (!mounted) return;
    await _run(() async {
      final data = await widget.api.postMap(
        'people/$_target/merge',
        data: {
          'source_ids': choices.keys.where((id) => id != _target).toList(),
        },
      );
      _finish('${data['id'] ?? _target}');
    });
  }

  Widget _thumbnail(String? url) => url == null
      ? const Icon(Icons.person_outline)
      : Image.network(
          widget.api.thumbnailUri(url).toString(),
          headers: widget.api.mediaHeaders,
          width: 48,
          height: 48,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const Icon(Icons.person_outline),
        );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('管理人物')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_error != null) ...[
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          TextButton(
            onPressed: _busy ? null : _load,
            child: const Text('重试加载'),
          ),
        ],
        TextField(
          controller: _name,
          enabled: !_busy && _ready,
          decoration: const InputDecoration(labelText: '人物名称'),
        ),
        SwitchListTile(
          title: const Text('隐藏该人物'),
          value: _hidden,
          onChanged: !_ready || _busy
              ? null
              : (v) => setState(() => _hidden = v),
        ),
        FilledButton(
          onPressed: !_ready || _busy
              ? null
              : () => _run(() async {
                  if (_name.text.trim().isEmpty) throw Exception('请输入人物名称');
                  await widget.api.patchMap(
                    'people/${widget.personId}',
                    data: {'name': _name.text.trim(), 'hidden': _hidden},
                  );
                  _finish(widget.personId);
                }),
          child: const Text('保存人物资料'),
        ),
        const SizedBox(height: 24),
        TextButton.icon(
          onPressed: () => setState(() => _mergeOpen = !_mergeOpen),
          icon: Icon(_mergeOpen ? Icons.expand_less : Icons.expand_more),
          label: const Text('合并重复人物'),
        ),
        if (_mergeOpen) ...[
          const Text('选择要合并的人物'),
          TextField(
            controller: _search,
            enabled: !_busy && _ready,
            decoration: const InputDecoration(labelText: '搜索人物'),
            onChanged: (_) {
              _debounce?.cancel();
              _generation++;
              _debounce = Timer(const Duration(milliseconds: 300), () {
                if (mounted) _loadPeople();
              });
            },
          ),
          if (_loading) const LinearProgressIndicator(),
          for (final person in _people)
            CheckboxListTile(
              title: Text('${person['name']}'),
              subtitle: Text('${person['face_count'] ?? 0} 张人脸'),
              secondary: _thumbnail(person['thumbnail_url'] as String?),
              value: _selected.containsKey('${person['id']}'),
              onChanged: _busy || !_ready
                  ? null
                  : (checked) => setState(() {
                      final id = '${person['id']}';
                      if (checked == true) {
                        _selected[id] = person;
                      } else {
                        _selected.remove(id);
                        if (_target == id) _target = widget.personId;
                      }
                    }),
            ),
          if (_next != null)
            TextButton(
              onPressed: _loading || _busy
                  ? null
                  : () => _loadPeople(append: true),
              child: const Text('继续读取人物'),
            ),
          if (!_loading && _people.isEmpty && _ready) const Text('没有其他符合条件的人物'),
          DropdownButtonFormField<String>(
            key: ValueKey(_target),
            initialValue: _target,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '保留人物'),
            items: [
              DropdownMenuItem(
                value: widget.personId,
                child: Text(widget.name, overflow: TextOverflow.ellipsis),
              ),
              ..._selected.entries.map(
                (e) => DropdownMenuItem(
                  value: e.key,
                  child: Text(
                    '${e.value['name']}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            onChanged: _busy || !_ready
                ? null
                : (v) => setState(() => _target = v!),
          ),
          Text('已选择 ${_selected.length} 个重复人物'),
          FilledButton(
            onPressed: _busy || !_ready || _selected.isEmpty ? null : _merge,
            child: Text(_busy ? '处理中…' : '合并人物'),
          ),
          const SizedBox(height: 24),
        ],
        TextButton.icon(
          onPressed: () => setState(() => _splitOpen = !_splitOpen),
          icon: Icon(_splitOpen ? Icons.expand_less : Icons.expand_more),
          label: const Text('纠正人脸归属'),
        ),
        if (_splitOpen) ...[
          const Text('选择要拆分的人脸'),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              childAspectRatio: .9,
            ),
            itemCount: _faces.length,
            itemBuilder: (_, index) {
              final face = _faces[index], id = '${_faces[index]['id']}';
              return InkWell(
                onTap: _busy
                    ? null
                    : () => setState(() {
                        if (!_facesSelected.remove(id)) _facesSelected.add(id);
                      }),
                child: Column(
                  children: [
                    Expanded(
                      child: _thumbnail(face['thumbnail_url'] as String?),
                    ),
                    Checkbox(
                      value: _facesSelected.contains(id),
                      onChanged: _busy
                          ? null
                          : (_) => setState(() {
                              if (!_facesSelected.remove(id))
                                _facesSelected.add(id);
                            }),
                    ),
                    Text(
                      '${face['video_title']} · ${((face['timestamp_ms'] as num? ?? 0) / 1000).round()} 秒',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              );
            },
          ),
          if (_faceMore)
            TextButton(
              onPressed: _faceBusy || _busy || !_ready
                  ? null
                  : () => _loadFaces(),
              child: Text(_faceBusy ? '正在读取人脸…' : '继续读取人脸'),
            ),
          TextField(
            controller: _splitName,
            enabled: !_busy && _ready,
            decoration: const InputDecoration(labelText: '拆分后人物名称（可选）'),
          ),
          OutlinedButton(
            onPressed: _busy || !_ready || _facesSelected.isEmpty
                ? null
                : () => _run(() async {
                    await widget.api.postMap(
                      'people/${widget.personId}/split',
                      data: {
                        'face_ids': _facesSelected.toList(),
                        'name': _splitName.text.trim(),
                      },
                    );
                    _finish(widget.personId);
                  }),
            child: const Text('拆分所选人脸'),
          ),
          const SizedBox(height: 24),
        ],
        TextButton(
          onPressed: !_ready || _busy
              ? null
              : () async {
                  if (!await _confirm('清除人物纠正样本', '清除长期记住的人脸参考样本，现有识别结果保持原样。'))
                    return;
                  if (!mounted) return;
                  await _run(() async {
                    await widget.api.delete(
                      'people/${widget.personId}/reference-samples',
                    );
                    _finish(widget.personId);
                  });
                },
          child: const Text('清除纠正样本'),
        ),
      ],
    ),
  );
}
