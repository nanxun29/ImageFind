import '../overlay_sheet.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../api.dart';
import '../models.dart';
import '../widgets.dart';

Future<String?> renamePerson(
  BuildContext context,
  ImageFindApi api,
  String id,
  String name,
) async {
  final result = await showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _CatalogEditDialog(
      title: '编辑人物',
      name: name,
      save: (value) =>
          api.patchMap('people/$id', data: {'name': value['name']}),
    ),
  );
  return result?['name'];
}

Future<void> showCollectionActions(
  BuildContext context,
  ImageFindApi api,
  String id,
) async {
  final action = await showAppBottomSheet<String>(
    context: context,
    scrollBody: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('编辑合集'),
            onTap: () => Navigator.pop(sheetContext, 'edit'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: const Text('解散合集'),
            onTap: () => Navigator.pop(sheetContext, 'delete'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  try {
    if (action == 'edit') {
      final data = await api.catalogMap(
        'collections/$id',
        query: {'summary_only': true, 'media_type': 'all'},
        force: true,
      );
      if (!context.mounted) return;
      final collection = CollectionRecord.fromJson(data);
      await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => _CatalogEditDialog(
          title: '编辑合集',
          name: collection.name,
          description: collection.description,
          save: (value) => api.patchMap('collections/$id', data: value),
        ),
      );
    } else {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          title: const Text('解散合集？'),
          content: const Text('只解散合集和其中的组织关系，视频文件会保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('解散合集'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      await api.delete('collections/$id');
      if (context.mounted) {
        showMessage(context, '合集已解散，视频文件已保留');
        if (context.canPop()) context.pop();
      }
    }
  } catch (error) {
    if (context.mounted) showMessage(context, '$error', error: true);
  }
}

class _CatalogEditDialog extends StatefulWidget {
  const _CatalogEditDialog({
    required this.title,
    required this.name,
    required this.save,
    this.description,
  });
  final String title, name;
  final String? description;
  final Future<Object?> Function(Map<String, String> value) save;
  @override
  State<_CatalogEditDialog> createState() => _CatalogEditDialogState();
}

class _CatalogEditDialogState extends State<_CatalogEditDialog> {
  late final _name = TextEditingController(text: widget.name);
  late final _description = TextEditingController(text: widget.description);
  final _form = GlobalKey<FormState>();
  bool _busy = false;
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    final value = {
      'name': _name.text.trim(),
      if (widget.description != null) 'description': _description.text.trim(),
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.save(value);
      if (mounted) {
        setState(() => _busy = false);
        showMessage(context, switch (widget.title) {
          '编辑人物' => '人物资料已保存',
          '编辑合集' => '合集已保存',
          '新建合集' => '合集已创建',
          _ => '资料已保存',
        });
        Navigator.pop(context, value);
      }
    } catch (error) {
      if (mounted)
        setState(() {
          _busy = false;
          _error = '$error';
        });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      scrollable: true,
      titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                autofocus: true,
                enabled: !_busy,
                decoration: const InputDecoration(labelText: '名称'),
                validator: (value) =>
                    value == null || value.trim().isEmpty ? '请输入名称' : null,
                onFieldSubmitted: (_) => _save(),
              ),
              if (widget.description != null)
                TextFormField(
                  controller: _description,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: '简介'),
                  minLines: 2,
                  maxLines: 5,
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? '保存中…' : '保存'),
        ),
      ],
    ),
  );
}

Future<void> createLibraryCollection(
  BuildContext context,
  ImageFindApi api,
) async {
  await showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _CatalogEditDialog(
      title: '新建合集',
      name: '',
      description: '',
      save: (value) => api.postMap('collections', data: value),
    ),
  );
}
