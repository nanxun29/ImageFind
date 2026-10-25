import 'package:flutter/material.dart';
import '../widgets.dart';
import '../api.dart';
import '../models.dart';

Future<bool> organizeVideo(
  BuildContext context,
  ImageFindApi api,
  VideoRecord video, {
  required bool collection,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) =>
          _VideoOrganizeDialog(api: api, video: video, collection: collection),
    ) ??
    false;

class _VideoOrganizeDialog extends StatefulWidget {
  const _VideoOrganizeDialog({
    required this.api,
    required this.video,
    required this.collection,
  });
  final ImageFindApi api;
  final VideoRecord video;
  final bool collection;
  @override
  State<_VideoOrganizeDialog> createState() => _VideoOrganizeDialogState();
}

class _VideoOrganizeDialogState extends State<_VideoOrganizeDialog> {
  List<Map<String, dynamic>> _items = [];
  final _selected = <String>{}, _existing = <String>{};
  bool _loading = true, _saving = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final values = await Future.wait([
        widget.api.catalogList(
          widget.collection ? 'collections' : 'tag-groups',
          force: true,
        ),
        widget.api.getMap('videos/${widget.video.id}'),
      ]);
      if (!mounted) return;
      final detail = values[1] as Map<String, dynamic>;
      setState(() {
        _items = values[0] as List<Map<String, dynamic>>;
        _existing.clear();
        if (widget.collection) {
          if (detail['collection_id'] != null)
            _existing.add('${detail['collection_id']}');
        } else {
          _existing.addAll(
            asJsonList(detail['tag_items']).map((t) => '${t['id']}'),
          );
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggle(String id, {Map<String, dynamic>? group}) => setState(() {
    if (_selected.remove(id)) return;
    if (widget.collection) _selected.clear();
    if (group?['selection_mode'] == 'single') {
      final ids = asJsonList(group!['tags']).map((t) => '${t['id']}').toSet();
      _selected.removeWhere(ids.contains);
    }
    _selected.add(id);
  });
  Future<void> _save() async {
    if (_saving || _selected.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.collection) {
        await widget.api.postMap(
          'collections/${_selected.first}/videos',
          data: {
            'video_ids': [widget.video.id],
            'append': true,
          },
        );
      } else {
        await widget.api.postMap(
          'videos/tags/bulk',
          data: {
            'video_ids': [widget.video.id],
            'tag_ids': _selected.toList(),
            'action': 'add',
          },
        );
      }
      if (mounted) {
        setState(() => _saving = false);
        showMessage(context, '整理已完成');
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted)
        setState(() {
          _saving = false;
          _error = '保存失败，已保留选择：$error';
        });
    }
  }

  Widget _choice(String id, String name, {Map<String, dynamic>? group}) =>
      CheckboxListTile(
        title: Text(name),
        subtitle: _existing.contains(id) ? const Text('已加入') : null,
        value: _selected.contains(id),
        onChanged: _saving ? null : (_) => _toggle(id, group: group),
        controlAffinity: ListTileControlAffinity.leading,
      );
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      title: Text(widget.collection ? '加入合集' : '加入分类'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_loading)
                const Center(child: CircularProgressIndicator())
              else if (_items.isEmpty)
                Text(widget.collection ? '暂无合集，请先创建。' : '暂无分类，请先创建。')
              else if (widget.collection)
                ..._items.map(
                  (item) => _choice('${item['id']}', '${item['name']}'),
                )
              else
                ..._items.expand(
                  (group) => [
                    Text(
                      '${group['name']} · ${group['selection_mode'] == 'single' ? '单选' : '多选'}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    ...asJsonList(group['tags']).map(
                      (tag) => _choice(
                        '${tag['id']}',
                        '${tag['name']}',
                        group: group,
                      ),
                    ),
                  ],
                ),
              if (_error != null) ...[
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                TextButton(
                  onPressed: _loading || _saving ? null : _load,
                  child: const Text('重新加载'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _loading || _saving || _selected.isEmpty ? null : _save,
          child: Text(_saving ? '保存中…' : '加入所选'),
        ),
      ],
    ),
  );
}
