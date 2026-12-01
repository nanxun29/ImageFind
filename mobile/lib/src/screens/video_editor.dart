import 'package:flutter/material.dart';
import '../widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api.dart';
import '../models.dart';
import '../state.dart';
import '../video_metadata.dart';

/// A focused editor uses the same partial-save contract as the full form.
class VideoEditorScreen extends ConsumerStatefulWidget {
  const VideoEditorScreen({super.key, required this.videoId, this.field});
  final String videoId;
  final String? field;
  @override
  ConsumerState<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends ConsumerState<VideoEditorScreen> {
  static const labels = {
    'title': '标题',
    'description': '简介',
    'catalog_code': '番号',
    'studio': '制作商',
    'series': '系列',
    'release_date': '发行日期',
  };
  final controllers = <String, TextEditingController>{};
  final actorController = TextEditingController();
  VideoMetadataRecord? original;
  List<CatalogTagGroup> groups = [];
  List<CollectionRecord> collections = [];
  final tags = <String>{};
  String query = '';
  String? error;
  bool loading = true, saving = false, advanced = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final api = ref.read(apiProvider);
      final data = await api.getMap('videos/${widget.videoId}');
      if (data['metadata_patch_mode'] != 'partial') {
        throw const ApiException('请先更新 ImageFind 服务器，再编辑视频资料');
      }
      final loadedGroups = widget.field == null || widget.field == 'tags'
          ? (await api.getList(
              'tag-groups',
            )).map(CatalogTagGroup.fromJson).toList()
          : <CatalogTagGroup>[];
      final loadedCollections = widget.field == null || widget.field == 'series'
          ? await api.collections()
          : <CollectionRecord>[];
      if (!mounted) return;
      original = VideoMetadataRecord.fromJson(data);
      for (final entry in original!.fields.entries) {
        controllers[entry.key] = TextEditingController(text: entry.value);
      }
      actorController.text = original!.actors.join('、');
      tags.addAll(original!.tagIds);
      groups = loadedGroups;
      collections = loadedCollections;
    } catch (e) {
      if (mounted) error = '$e';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _save() async {
    if (saving || original == null) return;
    final draft = {
      for (final entry in controllers.entries)
        if (widget.field == null || widget.field == entry.key)
          entry.key: entry.value.text,
    };
    final changes = original!.changes(draft, tags);
    if (widget.field == null) {
      final actors = actorController.text
          .split(RegExp('[、,，\\n]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
      if (actors.length > 100) {
        setState(() => error = '人物最多填写 100 个');
        return;
      }
      if (actors.join('\n') != original!.actors.join('\n'))
        changes['actors'] = actors;
    }
    if (tags.length > 100) {
      setState(() => error = '标签最多选择 100 个');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (changes.isNotEmpty)
        await ref
            .read(apiProvider)
            .updateVideoMetadata(widget.videoId, changes);
      if (mounted) {
        if (changes.isNotEmpty) showMessage(context, '资料已保存');
        Navigator.pop(context, changes.isNotEmpty);
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    actorController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.field == null ? '编辑资料' : '编辑${labels[widget.field] ?? '标签'}',
        ),
        actions: [
          TextButton(
            onPressed: loading || saving || original == null ? null : _save,
            child: Text(saving ? '保存中…' : '保存'),
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : original == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(error ?? '无法载入资料'),
                  TextButton(onPressed: _load, child: const Text('重试')),
                ],
              ),
            )
          : AbsorbPointer(
              absorbing: saving,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  for (final key in labels.keys)
                    if (widget.field == key ||
                        widget.field == null &&
                            (key == 'title' ||
                                key == 'description' ||
                                advanced)) ...[
                      TextField(
                        controller: controllers[key],
                        maxLength: VideoMetadataRecord.limits[key],
                        minLines: key == 'description' ? 3 : 1,
                        maxLines: key == 'description' ? 8 : 1,
                        decoration: InputDecoration(
                          labelText: labels[key],
                          counterText: '',
                          helperText: key == 'title'
                              ? '清空后使用文件名'
                              : key == 'series'
                              ? '选择已有系列或填写新名称；清空则移出系列'
                              : key == 'release_date'
                              ? '例如 2026-10-13'
                              : null,
                        ),
                      ),
                      if (key == 'description' && widget.field == null)
                        TextButton.icon(
                          onPressed: () => setState(() => advanced = !advanced),
                          icon: Icon(
                            advanced ? Icons.expand_less : Icons.expand_more,
                          ),
                          label: Text(advanced ? '收起编目信息' : '编目信息'),
                        ),
                      if (key == 'series' && collections.isNotEmpty)
                        DropdownButtonFormField<String>(
                          initialValue: null,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: '选择已有系列',
                          ),
                          items: collections
                              .map(
                                (c) => DropdownMenuItem(
                                  value: c.id,
                                  child: Text(
                                    c.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (id) {
                            controllers['series']!.text = collections
                                .firstWhere((c) => c.id == id)
                                .name;
                          },
                        ),
                      const SizedBox(height: 16),
                    ],
                  if (widget.field == null) ...[
                    TextField(
                      controller: actorController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: '人物',
                        helperText: '多个名字用顿号、逗号或换行分隔',
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],
                  if (widget.field == null || widget.field == 'tags') ...[
                    Text('标签', style: Theme.of(context).textTheme.titleMedium),
                    TextField(
                      decoration: const InputDecoration(labelText: '搜索标签'),
                      onChanged: (value) =>
                          setState(() => query = value.trim().toLowerCase()),
                    ),
                    if (groups.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('暂无可选标签'),
                      ),
                    for (final group in groups)
                      if (group.tags.any(
                        (tag) => tag.name.toLowerCase().contains(query),
                      )) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 20, bottom: 8),
                          child: Text(
                            '${group.name} · ${group.single ? '单选' : '多选'}',
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final tag in group.tags.where(
                              (tag) => tag.name.toLowerCase().contains(query),
                            ))
                              FilterChip(
                                label: Text(tag.name),
                                selected: tags.contains(tag.id),
                                onSelected: (selected) => setState(() {
                                  if (selected && group.single)
                                    tags.removeAll(group.tags.map((t) => t.id));
                                  selected
                                      ? tags.add(tag.id)
                                      : tags.remove(tag.id);
                                }),
                              ),
                          ],
                        ),
                      ],
                    if (groups.isNotEmpty &&
                        !groups.any(
                          (g) => g.tags.any(
                            (t) => t.name.toLowerCase().contains(query),
                          ),
                        ))
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('没有匹配的标签'),
                      ),
                  ],
                ],
              ),
            ),
    ),
  );
}

class VideoCollectionScreen extends ConsumerStatefulWidget {
  const VideoCollectionScreen({super.key, required this.videoId});
  final String videoId;
  @override
  ConsumerState<VideoCollectionScreen> createState() =>
      _VideoCollectionScreenState();
}

class _VideoCollectionScreenState extends ConsumerState<VideoCollectionScreen> {
  List<CollectionRecord>? collections;
  List<Map<String, dynamic>> groups = [];
  String? collectionId, parentId, error;
  bool saving = false, loadingGroups = false, groupsFailed = false;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => error = null);
    try {
      final api = ref.read(apiProvider);
      final video = await api.getMap('videos/${widget.videoId}');
      if (video['metadata_patch_mode'] != 'partial') {
        throw const ApiException('请先更新 ImageFind 服务器，再修改视频合集');
      }
      final data = await api.collections();
      if (mounted) setState(() => collections = data);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _select(String? id) async {
    final current = ++generation;
    setState(() {
      collectionId = id;
      parentId = null;
      groups = [];
      loadingGroups = true;
      groupsFailed = false;
      error = null;
    });
    try {
      final data = await ref
          .read(apiProvider)
          .getMap('collections/$id', query: {'media_type': 'all'});
      final result = <Map<String, dynamic>>[];
      void walk(List<Map<String, dynamic>> items, String prefix) {
        for (final item in items) {
          if (item['kind'] == 'group') {
            final label = '$prefix${item['name']}';
            result.add({'id': item['id'], 'name': label});
            walk(asJsonList(item['children']), '$label / ');
          }
        }
      }

      walk(asJsonList(data['items']), '');
      if (mounted && current == generation) setState(() => groups = result);
    } catch (e) {
      if (mounted && current == generation)
        setState(() {
          error = '$e';
          groupsFailed = true;
        });
    } finally {
      if (mounted && current == generation)
        setState(() => loadingGroups = false);
    }
  }

  Future<void> _save() async {
    if (saving || collectionId == null) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await ref
          .read(apiProvider)
          .assignVideoCollection(
            widget.videoId,
            collectionId!,
            parentId: parentId,
          );
      if (mounted) {
        showMessage(context, '已加入合集');
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('加入合集'),
        actions: [
          TextButton(
            onPressed:
                saving || loadingGroups || collectionId == null || groupsFailed
                ? null
                : _save,
            child: Text(saving ? '保存中…' : '保存'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (error != null) ...[
            Text(error!),
            TextButton(
              onPressed: collections == null
                  ? _load
                  : groupsFailed
                  ? () => _select(collectionId)
                  : _save,
              child: const Text('重试'),
            ),
          ],
          if (collections == null && error == null)
            const Center(child: CircularProgressIndicator()),
          if (collections?.isEmpty == true) const Text('暂无合集'),
          if (collections?.isNotEmpty == true)
            DropdownButtonFormField<String>(
              isExpanded: true,
              decoration: const InputDecoration(labelText: '合集'),
              items: collections!
                  .map(
                    (c) => DropdownMenuItem(
                      value: c.id,
                      child: Text(c.name, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
              onChanged: saving ? null : _select,
            ),
          const SizedBox(height: 16),
          if (loadingGroups) const LinearProgressIndicator(),
          if (collectionId != null && !loadingGroups)
            DropdownButtonFormField<String>(
              key: ValueKey(collectionId),
              initialValue: parentId ?? '',
              isExpanded: true,
              decoration: const InputDecoration(labelText: '分组'),
              items: [
                const DropdownMenuItem(value: '', child: Text('合集根目录')),
                ...groups.map(
                  (g) => DropdownMenuItem(
                    value: '${g['id']}',
                    child: Text(
                      '${g['name']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: saving
                  ? null
                  : (value) => setState(
                      () => parentId = value?.isEmpty == true ? null : value,
                    ),
            ),
          const SizedBox(height: 16),
          const Text('保留此视频已有的其他合集关联。'),
        ],
      ),
    ),
  );
}
