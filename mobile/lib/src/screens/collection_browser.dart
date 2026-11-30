import '../media_deletion_dialog.dart';
import '../back_navigation.dart';
import '../catalog_view.dart';
import 'shell.dart' show uploadIntoPage;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api.dart';
import '../collection_sort.dart';
import '../models.dart';
import '../state.dart';
import '../widgets.dart';
import 'catalog_actions.dart';
import 'collection_cover.dart';
import 'video_picker.dart';

class CollectionSortMenu extends StatelessWidget {
  const CollectionSortMenu({
    super.key,
    required this.value,
    required this.onChanged,
    this.inherited = false,
    this.allowInherit = true,
  });
  final CollectionSort value;
  final bool inherited, allowInherit;
  final ValueChanged<CollectionSort?> onChanged;
  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: '设置本层排序',
    onSelected: (choice) {
      if (choice == 'inherit') {
        onChanged(null);
        return;
      }
      if (choice == 'direction') {
        onChanged(CollectionSort(value.field, !value.descending));
        return;
      }
      onChanged(
        CollectionSort(choice, choice == 'added' || choice == 'updated'),
      );
    },
    itemBuilder: (_) => [
      if (allowInherit)
        CheckedPopupMenuItem(
          value: 'inherit',
          checked: inherited,
          child: const Text('继承上层排序'),
        ),
      for (final field in ['default', 'name', 'added', 'updated'])
        CheckedPopupMenuItem(
          value: field,
          checked: value.field == field,
          child: Text(CollectionSort(field).label),
        ),
      if (value.field != 'default') const PopupMenuDivider(),
      if (value.field != 'default')
        PopupMenuItem(
          value: 'direction',
          child: Text(value.descending ? '切换为升序 ↑' : '切换为降序 ↓'),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.sort, size: 20),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '${inherited ? '继承 · ' : ''}${value.label}${value.field == 'default'
                  ? ''
                  : value.descending
                  ? ' ↓'
                  : ' ↑'}',
            ),
          ),
        ],
      ),
    ),
  );
}

class CollectionBrowserScreen extends ConsumerStatefulWidget {
  const CollectionBrowserScreen({
    super.key,
    required this.id,
    this.parentId,
    this.initial,
  });
  final String id;
  final String? parentId;
  final CollectionRecord? initial;
  @override
  ConsumerState<CollectionBrowserScreen> createState() =>
      _CollectionBrowserScreenState();
}

class _CollectionBrowserScreenState
    extends ConsumerState<CollectionBrowserScreen> {
  final _items = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _breadcrumbs = [];
  Map<String, dynamic>? _collection;
  CollectionSortStore? _store;
  CollectionSort _sort = const CollectionSort();
  String? _cursor, _error;
  String _mediaType = 'all';
  bool _listMode = false;
  bool _loading = true, _opening = false;
  int _generation = 0;
  ImageFindApi get _api => ref.read(apiProvider);
  String get _key => widget.parentId == null
      ? 'collection:${widget.id}'
      : 'group:${widget.parentId}';
  Map<String, dynamic> get _query => {
    'parent_id': ?widget.parentId,
    'media_type': _mediaType,
    ..._sort.query,
  };
  @override
  void initState() {
    super.initState();
    _reload();
    _loadView();
  }

  Future<void> _loadView() async {
    final list = await readListView(_api, _key);
    if (mounted) setState(() => _listMode = list);
  }

  @override
  void didUpdateWidget(covariant CollectionBrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.parentId != widget.parentId) {
      _items.clear();
      _breadcrumbs = [];
      _collection = null;
      _loadView();
      _reload();
    }
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _cursor = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final store = CollectionSortStore(
        prefs,
        _api.serverRoot ?? '',
        '${_api.transferSession['account'] ?? 'admin'}',
      );
      var page = await _api.getMap(
        'collections/${widget.id}/directory',
        query: {'parent_id': ?widget.parentId, 'media_type': _mediaType},
      );
      final crumbs = asJsonList(page['breadcrumbs']);
      final sort = store.effective([
        'collection:${widget.id}',
        ...crumbs.map((b) => 'group:${b['id']}'),
      ]);
      if (sort.field != 'default') {
        page = await _api.getMap(
          'collections/${widget.id}/directory',
          query: {
            'parent_id': ?widget.parentId,
            'media_type': _mediaType,
            ...sort.query,
          },
        );
      }
      final replacement = asJsonList(page['items']).toList();
      final previousCount = _items.length;
      var nextCursor = page['next_cursor'] as String?;
      while (replacement.length < previousCount && nextCursor != null) {
        final more = await _api.getMap(
          'collections/${widget.id}/directory',
          query: {
            'parent_id': ?widget.parentId,
            'media_type': _mediaType,
            ...sort.query,
            'cursor': nextCursor,
          },
        );
        replacement.addAll(asJsonList(more['items']));
        nextCursor = more['next_cursor'] as String?;
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _store = store;
        _sort = sort;
        _breadcrumbs = crumbs;
        _collection = page['collection'] as Map<String, dynamic>;
        _items
          ..clear()
          ..addAll(replacement);
        _cursor = nextCursor;
      });
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = '$e');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _more() async {
    if (_loading || _cursor == null) return;
    final generation = _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await _api.getMap(
        'collections/${widget.id}/directory',
        query: {..._query, 'cursor': _cursor},
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(asJsonList(page['items']));
        _cursor = page['next_cursor'] as String?;
      });
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = '$e');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _changeSort(CollectionSort? value) async {
    try {
      await _store?.save(_key, value);
      if (mounted) await _reload();
    } catch (e) {
      if (mounted) showMessage(context, '排序保存失败：$e', error: true);
    }
  }

  Future<void> _editName({Map<String, dynamic>? group}) async {
    final controller = TextEditingController(
      text: group?['name']?.toString() ?? '',
    );
    final value = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(group == null ? '新建分组' : '重命名分组'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 255,
          decoration: const InputDecoration(labelText: '分组名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty)
                Navigator.pop(dialog, controller.text.trim());
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    // Dialog routes finish their reverse transition before disposing their controller.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    controller.dispose();
    if (value == null || !mounted) return;
    await _perform(() async {
      if (group == null) {
        await _api.postMap(
          'collections/${widget.id}/groups',
          data: {'name': value, 'parent_id': widget.parentId},
        );
      } else {
        await _api.patchMap(
          'collections/${widget.id}/groups/${group['id']}',
          data: {'name': value},
        );
      }
    });
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
      _api.catalogMemory.clear();
      if (mounted) await _reload();
    } catch (e) {
      if (mounted) showMessage(context, '$e', error: true);
    }
  }

  Future<void> _cover(String? groupId) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => CollectionCoverScreen(
          api: _api,
          collectionId: widget.id,
          groupId: groupId,
        ),
      ),
    );
    _api.catalogMemory.clear();
    if (mounted) await _reload();
  }

  Future<void> _actions(Map<String, dynamic> item) async {
    final group = item['kind'] == 'group';
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (group)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('重命名分组'),
                onTap: () => Navigator.pop(sheet, 'rename'),
              ),
            if (group)
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: const Text('设置本层封面'),
                onTap: () => Navigator.pop(sheet, 'cover'),
              ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outlined),
              title: const Text('移动到…'),
              onTap: () => Navigator.pop(sheet, 'move'),
            ),
            if (!group)
              ListTile(
                leading: const Icon(Icons.delete_forever_outlined),
                title: const Text('从媒体库删除视频…'),
                onTap: () => Navigator.pop(sheet, 'mediaDelete'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(group ? '删除分组，子项提升至上层' : '从本合集移除'),
              onTap: () => Navigator.pop(sheet, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      await _editName(group: item);
      return;
    }
    if (action == 'cover') {
      await _cover('${item['id']}');
      return;
    }
    if (action == 'move') {
      final target = await Navigator.of(context).push<Map<String, String?>>(
        MaterialPageRoute(
          builder: (_) => CollectionDestinationScreen(
            api: _api,
            collectionId: widget.id,
            excludedGroupId: group ? '${item['id']}' : null,
          ),
        ),
      );
      if (target == null || !mounted) return;
      await _perform(() async {
        await _api.postMap(
          'collections/operations',
          data: {
            'action': 'move',
            'source_collection_id': widget.id,
            'item_ids': [item['id']],
            'target_collection_id': target['collection_id'],
            'target_parent_id': target['parent_id'],
          },
        );
      });
      return;
    }
    if (group || action == 'mediaDelete') {
      await showSystemMediaDeletion(context, _api, [
        {
          'kind': group ? 'group' : 'video',
          'id': group ? item['id'] : item['video_id'],
          if (group) 'collection_id': widget.id,
        },
      ]);
      _api.catalogMemory.clear();
      if (mounted) await _reload();
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(group ? '删除分组？' : '从合集移除？'),
        content: Text(
          group ? '“${item['name']}”的子项将提升至上层，媒体文件会保留。' : '仅移除本合集中的引用，媒体文件会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (confirmed == true)
      await _perform(
        () => _api.delete(
          group
              ? 'collections/${widget.id}/groups/${item['id']}'
              : 'collections/${widget.id}/videos/${item['video_id']}',
        ),
      );
  }

  Future<void> _open(Map<String, dynamic> item) async {
    if (item['kind'] == 'group') {
      await context.push(
        '/collection/${widget.id}?parent=${Uri.encodeComponent('${item['id']}')}',
      );
      if (mounted) await _reload();
      return;
    }
    if (_opening) return;
    setState(() => _opening = true);
    try {
      // Complete the current level only, so image navigation also crosses page boundaries.
      final records = <VideoRecord>[];
      String? cursor;
      final cursors = <String>{};
      do {
        final page = await _api.getMap(
          'collections/${widget.id}/directory',
          query: {..._query, 'cursor': ?cursor},
        );
        records.addAll(
          asJsonList(page['items'])
              .where((i) => i['video'] != null)
              .map(
                (i) => VideoRecord.fromJson(i['video'] as Map<String, dynamic>),
              ),
        );
        cursor = page['next_cursor'] as String?;
      } while (cursor != null && cursors.add(cursor));
      if (!mounted) return;
      final video = records.where((v) => v.id == item['video_id']).firstOrNull;
      if (video == null) throw const ApiException('媒体已移动或删除，请刷新');
      final query = Uri(
        queryParameters: {
          'collection': widget.id,
          'scope': 'level',
          'parent': widget.parentId ?? '',
          'sort': _sort.field,
          'desc': '${_sort.descending}',
        },
      ).query;
      await context.push(
        '/player/${video.id}?$query',
        extra: PlaybackListEntry(video, records),
      );
    } catch (e) {
      if (mounted) showMessage(context, '打开失败：$e', error: true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _breadcrumbs.isEmpty
        ? (_collection?['name'] ?? widget.initial?.name ?? '合集').toString()
        : '${_breadcrumbs.last['name']}';
    final scope = AppBackScope.maybeOf(context);
    if (scope != null) {
      final parent = _breadcrumbs.length > 1
          ? _breadcrumbs[_breadcrumbs.length - 2]['id']
          : null;
      scope.parentLocation = widget.parentId == null
          ? '/library'
          : Uri(
              path: '/collection/${widget.id}',
              queryParameters: {if (parent != null) 'parent': '$parent'},
            ).toString();
    }
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(onPressed: () => Navigator.of(context).maybePop()),
        title: Text(title),
        actions: [
          IconButton(
            tooltip: '上传媒体',
            icon: const Icon(Icons.upload_outlined),
            onPressed: () => uploadIntoPage(context, ref, {
              'collection_id': widget.id,
              'collection_parent_id': widget.parentId,
            }),
          ),
          IconButton(
            tooltip: _listMode ? '网格展示' : '列表展示',
            icon: Icon(_listMode ? Icons.grid_view : Icons.view_list_outlined),
            onPressed: () async {
              final value = !_listMode;
              await saveListView(_api, _key, value);
              if (mounted) setState(() => _listMode = value);
            },
          ),
          IconButton(
            tooltip: '设置本层封面',
            onPressed: () => _cover(widget.parentId),
            icon: const Icon(Icons.image_outlined),
          ),
          if (widget.parentId == null)
            IconButton(
              tooltip: '合集操作',
              icon: const Icon(Icons.more_horiz),
              onPressed: () async {
                await showCollectionActions(context, _api, widget.id);
                if (mounted) await _reload();
              },
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: CustomScrollView(
          key: PageStorageKey(
            'collection:${widget.id}:${widget.parentId ?? 'root'}',
          ),
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          TextButton(
                            onPressed: widget.parentId == null
                                ? null
                                : () =>
                                      context.push('/collection/${widget.id}'),
                            child: Text(
                              '${_collection?['name'] ?? widget.initial?.name ?? '合集'}',
                            ),
                          ),
                          for (final crumb in _breadcrumbs) ...[
                            const Icon(Icons.chevron_right, size: 18),
                            TextButton(
                              onPressed: crumb['id'] == widget.parentId
                                  ? null
                                  : () => context.push(
                                      '/collection/${widget.id}?parent=${crumb['id']}',
                                    ),
                              child: Text('${crumb['name']}'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (widget.parentId == null &&
                        '${_collection?['description'] ?? ''}'.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text('${_collection!['description']}'),
                      ),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: _loading ? null : () => _editName(),
                          icon: const Icon(Icons.create_new_folder_outlined),
                          label: const Text('新建分组'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _loading
                              ? null
                              : () => _perform(
                                  () => addUnassignedVideos(
                                    context,
                                    _api,
                                    widget.id,
                                    parentId: widget.parentId,
                                  ),
                                ),
                          icon: const Icon(Icons.add),
                          label: const Text('添加媒体'),
                        ),
                        CollectionSortMenu(
                          value: _sort,
                          inherited: _store?.own(_key) == null,
                          onChanged: _changeSort,
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final type in [
                          ('all', '全部'),
                          ('video', '视频'),
                          ('image', '图片'),
                        ])
                          ChoiceChip(
                            label: Text(type.$2),
                            selected: _mediaType == type.$1,
                            onSelected: (_) {
                              _mediaType = type.$1;
                              _reload();
                            },
                          ),
                      ],
                    ),
                    if (_opening) const LinearProgressIndicator(),
                    if (_error != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '目录加载失败：$_error',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                          TextButton(
                            onPressed: _reload,
                            child: const Text('刷新目录'),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            if (_items.isEmpty && !_loading && _error == null)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('当前层级为空')),
              ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              sliver: SliverLayoutBuilder(
                builder: (context, constraints) {
                  if (_listMode)
                    return SliverList(
                      delegate: SliverChildBuilderDelegate((context, index) {
                        final item = _items[index];
                        final group = item['kind'] == 'group';
                        final record = item['video'];
                        final detail = group
                            ? '${item['video_count']} 项媒体'
                            : record is Map
                            ? '${record['media_type'] == 'image' ? '图片' : formatDuration((record['duration_ms'] as num?)?.toInt() ?? 0)} · ${(((record['size_bytes'] as num?)?.toInt() ?? 0) / 1048576).toStringAsFixed(1)} MB'
                            : '';
                        return ListTile(
                          key: ValueKey(item['id']),
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 6,
                          ),
                          leading: SizedBox(
                            width: 80,
                            height: 56,
                            child: MediaCover(
                              api: _api,
                              url: item['thumbnail_url'] as String?,
                            ),
                          ),
                          title: Text(
                            '${item['name']}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '$detail${item['updated_at'] == null ? '' : " · ${item['updated_at'].toString().split('T').first}"}',
                          ),
                          trailing: IconButton(
                            tooltip: '操作 ${item['name']}',
                            icon: const Icon(Icons.more_vert),
                            onPressed: () => _actions(item),
                          ),
                          onTap: () => _open(item),
                          onLongPress: () => _actions(item),
                        );
                      }, childCount: _items.length),
                    );
                  final columns = constraints.crossAxisExtent >= 840
                      ? 4
                      : constraints.crossAxisExtent >= 620
                      ? 3
                      : 2;
                  final width =
                      (constraints.crossAxisExtent - (columns - 1) * 8) /
                      columns;
                  final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                  return SliverGrid(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final item = _items[index],
                          group = item['kind'] == 'group';
                      return InkWell(
                        onTap: _opening ? null : () => _open(item),
                        onLongPress: () => _actions(item),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AspectRatio(
                              aspectRatio: 16 / 9,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  MediaCover(
                                    api: _api,
                                    url: item['thumbnail_url'] as String?,
                                  ),
                                  Positioned(
                                    left: 4,
                                    top: 4,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.surface,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.all(4),
                                        child: Icon(
                                          group
                                              ? Icons.folder_outlined
                                              : item['media_type'] == 'image'
                                              ? Icons.image_outlined
                                              : Icons.play_arrow,
                                          size: 20,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${item['name'] ?? '未命名'}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                                SizedBox(
                                  width: 48,
                                  height: 48,
                                  child: IconButton(
                                    tooltip: '操作 ${item['name']}',
                                    onPressed: () => _actions(item),
                                    icon: const Icon(Icons.more_vert),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              group
                                  ? '${item['video_count']} 项媒体'
                                  : item['media_type'] == 'image'
                                  ? '图片'
                                  : '视频',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      );
                    }, childCount: _items.length),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 8,
                      mainAxisSpacing: 16,
                      mainAxisExtent: width * 9 / 16 + 64 * scale + 28 * scale,
                    ),
                  );
                },
              ),
            ),
            SliverToBoxAdapter(
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: _loading
                        ? const CircularProgressIndicator()
                        : _cursor != null
                        ? TextButton(
                            onPressed: _more,
                            child: const Text('加载更多'),
                          )
                        : const SizedBox(height: 16),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CollectionDestinationScreen extends StatefulWidget {
  const CollectionDestinationScreen({
    super.key,
    required this.api,
    required this.collectionId,
    this.excludedGroupId,
  });
  final ImageFindApi api;
  final String collectionId;
  final String? excludedGroupId;
  @override
  State<CollectionDestinationScreen> createState() =>
      _CollectionDestinationScreenState();
}

class _CollectionDestinationScreenState
    extends State<CollectionDestinationScreen> {
  late String _collection = widget.collectionId;
  String? _parent;
  List<Map<String, dynamic>> _crumbs = [], _groups = [];
  List<CollectionRecord> _collections = [];
  bool _loading = true;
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
      _collections = await widget.api.collections(force: true);
      final groups = <Map<String, dynamic>>[];
      String? cursor;
      do {
        final page = await widget.api.getMap(
          'collections/$_collection/directory',
          query: {'parent_id': ?_parent, 'cursor': ?cursor},
        );
        _crumbs = asJsonList(page['breadcrumbs']);
        groups.addAll(
          asJsonList(page['items']).where(
            (i) => i['kind'] == 'group' && i['id'] != widget.excludedGroupId,
          ),
        );
        cursor = page['next_cursor'] as String?;
      } while (cursor != null);
      if (mounted) setState(() => _groups = groups);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('选择移动位置')),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(16),
      child: FilledButton(
        onPressed: _loading || _error != null
            ? null
            : () => Navigator.pop(context, {
                'collection_id': _collection,
                'parent_id': _parent,
              }),
        child: const Text('移动到当前层级'),
      ),
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: DropdownButtonFormField<String>(
            initialValue: _collection,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '目标合集'),
            items: _collections
                .map(
                  (c) => DropdownMenuItem(
                    value: c.id,
                    child: Text(c.name, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: _loading
                ? null
                : (id) {
                    if (id != null) {
                      _collection = id;
                      _parent = null;
                      _load();
                    }
                  },
          ),
        ),
        if (_parent != null)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: const Text('返回上层'),
            subtitle: Text(_crumbs.map((c) => '${c['name']}').join(' / ')),
            onTap: _loading
                ? null
                : () {
                    _parent = _crumbs.length > 1
                        ? '${_crumbs[_crumbs.length - 2]['id']}'
                        : null;
                    _load();
                  },
          ),
        if (_error != null)
          TextButton(onPressed: _load, child: Text('加载失败，重试：$_error')),
        if (_loading) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            itemCount: _groups.length,
            itemBuilder: (_, i) => ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text('${_groups[i]['name']}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _loading
                  ? null
                  : () {
                      _parent = '${_groups[i]['id']}';
                      _load();
                    },
            ),
          ),
        ),
      ],
    ),
  );
}
