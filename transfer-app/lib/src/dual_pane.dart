import 'media_types.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'saf_documents.dart';
import 'system_api.dart';

typedef PaneAction =
    Future<void> Function(
      List<Map<String, dynamic>>,
      Map<String, dynamic>,
      bool,
    );

class PaneLocation {
  PaneLocation({required this.local});
  bool local;
  String? uri, collection, parent, archiveId;
  bool canMoveArchive = false;
  String archivePath = '', archiveName = '';
  String label = '根目录';
  String pathLabel = '';
  final history = <Map<String, dynamic>>[];
  final selected = <String>{};
  List<Map<String, dynamic>> rows = [];
  final scroll = ScrollController();
  bool loading = false;
  String? error;
  int generation = 0;
  Map<String, dynamic> get location => {
    'archive_id': archiveId,
    'archive_path': archivePath,
    'archive_name': archiveName,
    'archive_can_move': canMoveArchive,
    'local': local,
    'uri': uri,
    'collection_id': collection,
    'parent_id': parent,
    'label': label,
    'path_label': pathLabel,
  };
  void restore(Map<String, dynamic> value) {
    archiveId = value['archive_id'] as String?;
    archivePath = '${value['archive_path'] ?? ''}';
    archiveName = '${value['archive_name'] ?? ''}';
    canMoveArchive = value['archive_can_move'] == true;
    local = value['local'] == true;
    uri = value['uri'] as String?;
    collection = value['collection_id'] as String?;
    parent = value['parent_id'] as String?;
    label = '${value['label'] ?? '根目录'}';
    pathLabel = '${value['path_label'] ?? (collection == null ? '' : label)}';
    selected.clear();
  }
}

class DualPaneBrowser extends StatefulWidget {
  const DualPaneBrowser({
    super.key,
    required this.api,
    required this.sourceId,
    required this.onTransfer,
    required this.onSetup,
    required this.onDestinationChanged,
    required this.onCollectionOperation,
  });
  final TransferApi api;
  final String sourceId;
  final PaneAction onTransfer;
  final Future<void> Function(Map<String, dynamic>) onCollectionOperation;
  final VoidCallback onSetup;
  final ValueChanged<Map<String, dynamic>> onDestinationChanged;
  @override
  State<DualPaneBrowser> createState() => DualPaneBrowserState();
}

class DualPaneBrowserState extends State<DualPaneBrowser> {
  static const channel = MethodChannel('imagefind/saf');
  final panes = [PaneLocation(local: true), PaneLocation(local: false)];
  int active = 0;
  String mediaFilter = 'all';
  bool expanded = false, working = false;
  String get storageKey => 'dual_panes:${widget.api.root}:${widget.sourceId}';
  @override
  void initState() {
    super.initState();
    restore();
  }

  @override
  void didUpdateWidget(covariant DualPaneBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceId != widget.sourceId) restore();
  }

  @override
  void dispose() {
    for (final p in panes) {
      p.generation++;
      p.scroll.dispose();
    }
    super.dispose();
  }

  Future<void> restore() async {
    for (final pane in panes) {
      pane.generation++;
      pane.history.clear();
      pane.selected.clear();
      pane.rows = [];
      if (!pane.local) pane.restore({'local': false});
    }
    try {
      final raw = await TransferApi.storage.read(key: storageKey);
      if (raw != null) {
        final saved = jsonDecode(raw) as List;
        for (var i = 0; i < 2; i++) {
          panes[i].restore(Map<String, dynamic>.from(saved[i]));
        }
      }
    } catch (_) {
      /* A missing or obsolete pane record starts at the root. */
    }
    if (!mounted) return;
    await Future.wait(panes.map(load));
  }

  Map<String, dynamic> get uploadDestination {
    final pane = panes[active].local ? panes[1 - active] : panes[active];
    return pane.local
        ? {'label': ''}
        : {...pane.location, 'label': pane.pathLabel};
  }

  Future<void> refresh() => Future.wait(panes.map(load));

  Future<void> persist() => TransferApi.storage.write(
    key: storageKey,
    value: jsonEncode(panes.map((p) => p.location).toList()),
  );
  String key(Map<String, dynamic> row) =>
      '${row['archive_path'] ?? row['uri'] ?? row['item_id'] ?? row['id']}';
  Future<List<Map<String, dynamic>>> cloudRows(
    String? collection,
    String? parent,
  ) async {
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final query = Uri(
        queryParameters: {
          'source_id': widget.sourceId,
          'media_type': 'all',
          'collection_id': ?collection,
          'parent_id': ?parent,
          'offset': '$offset',
          'limit': '100',
        },
      ).query;
      final result = await widget.api.map(
        'direct-transfers/catalog/directory?$query',
      );
      rows.addAll(
        (result['items'] as List).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      if (result['more'] != true) break;
      final next = (result['next_offset'] as num).toInt();
      if (next <= offset) break;
      offset = next;
    }
    return rows;
  }

  Future<void> load(PaneLocation pane) async {
    final generation = ++pane.generation;
    if (!pane.local) widget.onDestinationChanged(pane.location);
    if (mounted)
      setState(() {
        pane.loading = true;
        pane.error = null;
      });
    try {
      Map<String, dynamic>? archiveResult;
      if (pane.archiveId != null) {
        archiveResult = await channel
            .invokeMapMethod<String, dynamic>('archiveList', {
              'archive_id': pane.archiveId,
              'path': pane.archivePath,
              'password': await TransferApi.storage.read(
                key: 'archive_password:${pane.archiveId}',
              ),
            });
        pane.canMoveArchive = archiveResult?['can_move'] == true;
      }
      final rows = archiveResult != null
          ? (archiveResult['items'] as List)
                .map((r) => Map<String, dynamic>.from(r as Map))
                .toList()
          : pane.local
          ? pane.uri == null
                ? <Map<String, dynamic>>[]
                : (await channel.invokeListMethod<dynamic>('browseDirectory', {
                            'uri': pane.uri,
                          }) ??
                          [])
                      .map((e) => Map<String, dynamic>.from(e as Map))
                      .toList()
          : widget.sourceId.isEmpty
          ? <Map<String, dynamic>>[]
          : await cloudRows(pane.collection, pane.parent);
      if (mounted && generation == pane.generation)
        setState(() {
          pane.rows = rows;
          pane.selected.removeWhere((id) => !rows.any((r) => key(r) == id));
        });
    } catch (e) {
      if (mounted && generation == pane.generation)
        setState(() => pane.error = '$e');
    } finally {
      if (mounted && generation == pane.generation)
        setState(() => pane.loading = false);
    }
  }

  Future<void> chooseLocal(PaneLocation pane) async {
    final docs = PlatformDocumentStager();
    await docs.resolveSupport();
    final uri = await docs.pickDirectory();
    if (uri == null || !mounted) return;
    final name = await channel.invokeMethod<String>('directoryName', {
      'treeUri': uri,
    });
    if (!mounted) return;
    pane.history.clear();
    pane.restore({'local': true, 'uri': uri, 'label': name ?? '本机目录'});
    await persist();
    await load(pane);
  }

  Future<void> navigate(PaneLocation pane, Map<String, dynamic> row) async {
    pane.history.add({
      ...pane.location,
      'scroll': pane.scroll.hasClients ? pane.scroll.offset : 0,
    });
    pane.selected.clear();
    if (pane.archiveId != null) {
      pane.archivePath = '${row['archive_path']}';
    } else if (pane.local) {
      pane.uri = '${row['uri']}';
    } else {
      pane.collection = '${row['collection_id'] ?? pane.collection}';
      pane.parent = row['kind'] == 'collection'
          ? null
          : '${row['parent_id'] ?? row['id']}';
    }
    pane.label = '${row['name']}';
    pane.pathLabel = [
      pane.pathLabel,
      pane.label,
    ].where((part) => part.isNotEmpty).join(' / ');
    await persist();
    await load(pane);
    if (pane.scroll.hasClients) pane.scroll.jumpTo(0);
  }

  Future<void> previewSelection(PaneLocation pane) async {
    final images = pane.rows.where((r) => r['kind'] == 'image').toList();
    final selected = pane.rows.firstWhere(
      (r) => pane.selected.contains(key(r)),
    );
    Future<String> local(Map<String, dynamic> row) async {
      if (pane.archiveId == null) return '${row['uri']}';
      final rows = await channel.invokeListMethod<dynamic>('archiveExtract', {
        'archive_id': pane.archiveId,
        'paths': [row['archive_path']],
        'key': 'preview_${taskId()}',
        'password': await TransferApi.storage.read(
          key: 'archive_password:${pane.archiveId}',
        ),
      });
      if (rows == null || rows.isEmpty) throw StateError('无法读取所选条目');
      return '${(rows.first as Map)['uri']}';
    }

    if (selected['kind'] == 'video') {
      if (!pane.local) throw StateError('视频播放请使用主 App；可从此处下载原件');
      final uri = await local(selected);
      await channel.invokeMethod<void>('mediaOpen', {
        'uri': uri,
        'name': selected['name'],
      });
      return;
    }
    var index = images.indexOf(selected);
    Future<Uint8List> bytes(Map<String, dynamic> row) async =>
        await channel.invokeMethod<Uint8List>('imagePreview', {
          'uri': await local(row),
        }) ??
        Uint8List(0);
    Future<Uint8List>? imageBytes = pane.local ? bytes(images[index]) : null;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final row = images[index];
          void change(int step) => update(() {
            index += step;
            imageBytes = pane.local ? bytes(images[index]) : null;
          });
          Widget error(Object reason, StackTrace? stack) => Center(
            child: Text('预览失败：$reason\n仍可传输原件', textAlign: TextAlign.center),
          );
          return Dialog.fullscreen(
            child: Scaffold(
              appBar: AppBar(
                title: Text('${row['name']}'),
                leading: IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              body: Column(
                children: [
                  Expanded(
                    child: InteractiveViewer(
                      minScale: 0.5,
                      maxScale: 8,
                      child: pane.local
                          ? FutureBuilder<Uint8List>(
                              future: imageBytes,
                              builder: (context, state) => state.hasError
                                  ? error(state.error!, null)
                                  : state.hasData
                                  ? Image.memory(
                                      state.data!,
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, e, stack) =>
                                          error(e, stack),
                                    )
                                  : const Center(
                                      child: CircularProgressIndicator(),
                                    ),
                            )
                          : Image.network(
                              '${widget.api.root}/api/v1/media/${row['video_id'] ?? row['id']}/preview',
                              headers: widget.api.headers.map(
                                (k, v) => MapEntry(k, v),
                              ),
                              fit: BoxFit.contain,
                              errorBuilder: (_, e, stack) => error(e, stack),
                            ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '${index + 1}/${images.length} · ${row['size_bytes'] ?? row['size'] ?? 0} 字节',
                    ),
                  ),
                  SafeArea(
                    child: Wrap(
                      spacing: 12,
                      children: [
                        IconButton(
                          tooltip: '上一张',
                          onPressed: index > 0 ? () => change(-1) : null,
                          icon: const Icon(Icons.chevron_left),
                        ),
                        FilledButton(
                          onPressed: () {
                            setState(() {
                              pane.selected
                                ..clear()
                                ..add(key(row));
                            });
                            Navigator.pop(context);
                          },
                          child: const Text('选择此图片'),
                        ),
                        IconButton(
                          tooltip: '下一张',
                          onPressed: index + 1 < images.length
                              ? () => change(1)
                              : null,
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> openArchive(PaneLocation pane, Map<String, dynamic> row) async {
    String? password;
    while (mounted) {
      try {
        final result = await channel
            .invokeMapMethod<String, dynamic>('archiveOpen', {
              'uri': row['uri'],
              'parent': pane.uri,
              'name': row['name'],
              'password': password,
            });
        if (result == null || !mounted) return;
        if (result['encrypted'] == true && password == null) {
          final controller = TextEditingController();
          password = await showDialog<String>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('压缩包密码'),
              content: TextField(
                controller: controller,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, controller.text),
                  child: const Text('解锁'),
                ),
              ],
            ),
          );
          controller.dispose();
          if (password == null) return;
          continue;
        }
        final id = '${result['archive_id']}';
        if (password != null)
          await TransferApi.storage.write(
            key: 'archive_password:$id',
            value: password,
          );
        pane.history.add({...pane.location});
        pane.archiveId = id;
        pane.archivePath = '';
        pane.archiveName = '${row['name']}';
        pane.label = '${row['name']}';
        pane.pathLabel = pane.label;
        pane.canMoveArchive = result['can_move'] == true;
        await persist();
        await load(pane);
        return;
      } on PlatformException catch (error) {
        if (!mounted) return;
        final controller = TextEditingController();
        password = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('无法打开压缩包'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error.message ?? '压缩包损坏、格式不支持或需要密码'),
                TextField(
                  controller: controller,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '密码（如需要）'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, controller.text),
                child: const Text('重试'),
              ),
            ],
          ),
        );
        controller.dispose();
        if (password == null) return;
      }
    }
  }

  Future<void> back(PaneLocation pane) async {
    if (pane.history.isEmpty) return;
    final previous = pane.history.removeLast();
    pane.restore(previous);
    await persist();
    await load(pane);
    if (mounted)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (pane.scroll.hasClients)
          pane.scroll.jumpTo(
            ((previous['scroll'] as num?)?.toDouble() ?? 0).clamp(
              0,
              pane.scroll.position.maxScrollExtent,
            ),
          );
      });
  }

  Future<List<Map<String, dynamic>>> expand(
    PaneLocation pane,
    List<Map<String, dynamic>> rows, {
    String prefix = '',
    int depth = 0,
  }) async {
    if (depth > 32) throw StateError('目录层级过深，请分批选择');
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (!isDirectoryRow(row)) {
        result.add({...row, 'relativePath': prefix});
        continue;
      }
      final children = pane.local
          ? (await channel.invokeListMethod<dynamic>('browseDirectory', {
                      'uri': row['uri'],
                    }) ??
                    [])
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList()
          : await cloudRows(
              '${row['collection_id'] ?? pane.collection}',
              row['kind'] == 'collection'
                  ? null
                  : '${row['parent_id'] ?? row['id']}',
            );
      result.addAll(
        await expand(
          pane,
          children,
          prefix: [
            prefix,
            '${row['name']}',
          ].where((p) => p.isNotEmpty).join('/'),
          depth: depth + 1,
        ),
      );
    }
    return result;
  }

  Future<void> operate(bool move) async {
    if (working) return;
    final source = panes[active], target = panes[1 - active];
    final selected = source.rows
        .where((r) => source.selected.contains(key(r)))
        .toList();
    if (selected.isEmpty) return;
    setState(() => working = true);
    try {
      if (target.local && target.uri == null) {
        await chooseLocal(target);
        if (target.uri == null) return;
      }
      if (!target.local && widget.sourceId.isEmpty) {
        widget.onSetup();
        return;
      }
      if (target.archiveId != null) throw StateError('暂不支持向压缩包内粘贴，请在目标栏返回本机目录');
      if (source.archiveId != null) {
        if (move && !source.canMoveArchive) throw StateError('此压缩包仅支持解压复制');
        await widget.onTransfer(selected, {
          ...target.location,
          'source_local': true,
          'archive_source': source.location,
          'label': target.local ? target.label : target.pathLabel,
        }, move);
      } else if (!source.local && !target.local) {
        if (target.collection == null && !move)
          throw StateError('请在目标栏打开一个合集后复制');
        if (!mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(move ? '移动合集归属' : '复制到另一合集'),
            content: Text(
              '${selected.length} 项 → ${target.label}\n${move ? '仅调整当前来源的归属，其他合集引用保留。' : '共享同一视频原文件，不增加云盘占用。'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        // Root collections are destinations themselves. Open the source before
        // arranging references so an operation always names a source membership.
        if (source.collection == null && selected.any(isDirectoryRow))
          throw StateError('请先打开来源合集，再选择视频或分组');
        await widget.onCollectionOperation({
          'action': move ? 'move' : 'copy',
          'source_collection_id': source.collection,
          'item_ids': selected.map((r) => r['item_id'] ?? r['id']).toList(),
          'target_collection_id': target.collection,
          'target_parent_id': target.parent,
        });
      } else {
        final videos = await expand(source, selected);
        if (videos.isEmpty) throw StateError('所选目录中没有可读取的视频');
        await widget.onTransfer(videos, {
          ...target.location,
          'label': target.local ? target.label : target.pathLabel,
          'source_local': source.local,
        }, move && source.local && target.local);
      }
      source.selected.clear();
      await Future.wait(panes.map(load));
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Widget pane(int index) {
    final p = panes[index];
    final visibleRows = p.rows
        .where(
          (r) =>
              mediaFilter == 'all' ||
              isDirectoryRow(r) ||
              r['kind'] == mediaFilter,
        )
        .toList();
    final selected = active == index;
    final colors = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => setState(() => active = index),
      child: Column(
        children: [
          Material(
            color: selected ? colors.primaryContainer : colors.surfaceContainer,
            child: Row(
              children: [
                Expanded(
                  child: PopupMenuButton<String>(
                    tooltip: '切换位置',
                    onSelected: (value) async {
                      setState(() => active = index);
                      if (value == 'local') {
                        await chooseLocal(p);
                      } else {
                        p.history.clear();
                        p.restore({'local': false});
                        await persist();
                        await load(p);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'local', child: Text('本机授权目录')),
                      PopupMenuItem(value: 'cloud', child: Text('云端合集')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            p.local
                                ? Icons.phone_android
                                : Icons.cloud_outlined,
                            size: 18,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              p.local ? '本机' : '云端合集',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(Icons.expand_more, size: 16),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '上一级',
                  onPressed: p.history.isEmpty ? null : () => back(p),
                  icon: const Icon(Icons.arrow_upward, size: 19),
                ),
              ],
            ),
          ),
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            title: Tooltip(
              message: p.label,
              child: Text(
                p.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            subtitle: Text(
              '${p.rows.length} 项 · 已选 ${p.selected.length}',
              style: const TextStyle(fontSize: 11),
            ),
            onTap: () => setState(() => active = index),
          ),
          const Divider(height: 1),
          if (p.loading) const LinearProgressIndicator(),
          Expanded(
            child: p.error != null
                ? SingleChildScrollView(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(p.error!),
                        ),
                        TextButton(
                          onPressed: () => load(p),
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  )
                : p.local && p.uri == null
                ? Center(
                    child: TextButton(
                      onPressed: () => chooseLocal(p),
                      child: const Text('授权本机目录'),
                    ),
                  )
                : !p.local && widget.sourceId.isEmpty
                ? Center(
                    child: TextButton(
                      onPressed: widget.onSetup,
                      child: const Text('设置连接'),
                    ),
                  )
                : visibleRows.isEmpty
                ? const Center(
                    child: Text('暂无视频或文件夹', textAlign: TextAlign.center),
                  )
                : ListView.builder(
                    controller: p.scroll,
                    itemCount: visibleRows.length,
                    itemBuilder: (context, i) {
                      final row = visibleRows[i];
                      final id = key(row);
                      final checked = p.selected.contains(id);
                      final folder = isDirectoryRow(row);
                      return Material(
                        key: ValueKey(id),
                        color: checked
                            ? colors.secondaryContainer
                            : Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            setState(() => active = index);
                            if (row['kind'] == 'archive' &&
                                p.archiveId == null &&
                                p.selected.isEmpty) {
                              openArchive(p, row);
                            } else if (folder && p.selected.isEmpty) {
                              navigate(p, row);
                            } else {
                              setState(
                                () => checked
                                    ? p.selected.remove(id)
                                    : p.selected.add(id),
                              );
                            }
                          },
                          onLongPress: () => setState(() {
                            active = index;
                            checked
                                ? p.selected.remove(id)
                                : p.selected.add(id);
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip:
                                      '${checked ? '取消选择' : '选择'} ${row['name']}',
                                  onPressed: () => setState(() {
                                    active = index;
                                    checked
                                        ? p.selected.remove(id)
                                        : p.selected.add(id);
                                  }),
                                  icon: Icon(
                                    checked
                                        ? Icons.check_circle
                                        : folder
                                        ? Icons.folder_outlined
                                        : row['kind'] == 'image'
                                        ? Icons.image_outlined
                                        : row['kind'] == 'archive'
                                        ? Icons.folder_zip_outlined
                                        : row['kind'] == 'video'
                                        ? Icons.video_file_outlined
                                        : Icons.insert_drive_file_outlined,
                                    size: 20,
                                    color: checked ? colors.primary : null,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Tooltip(
                                    message: '${row['name']}',
                                    child: Text(
                                      '${row['name']}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = panes[active], target = panes[1 - active];
    final localCopy = source.local && target.local;
    final archiveCopy = source.archiveId != null;
    final cloudCopy = !source.local && !target.local;
    final label = archiveCopy
        ? (target.local ? '解压复制' : '解压并上传')
        : localCopy
        ? '复制到另一栏'
        : cloudCopy
        ? '复制引用'
        : source.local
        ? '上传到另一栏'
        : '下载到另一栏';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: () => setState(() => active = 1 - active),
                child: Text('当前：${active == 0 ? '左' : '右'}栏'),
              ),
              IconButton(
                tooltip: expanded ? '显示双栏' : '展开当前栏',
                onPressed: () => setState(() => expanded = !expanded),
                icon: Icon(
                  expanded ? Icons.view_column_outlined : Icons.open_in_full,
                ),
              ),
              IconButton(
                tooltip: '刷新两栏',
                onPressed: working ? null : () => Future.wait(panes.map(load)),
                icon: const Icon(Icons.refresh),
              ),
              TextButton(
                onPressed: () => setState(() {
                  final visible = source.rows
                      .where(
                        (r) =>
                            mediaFilter == 'all' ||
                            isDirectoryRow(r) ||
                            r['kind'] == mediaFilter,
                      )
                      .toList();
                  if (visible.every((r) => source.selected.contains(key(r))))
                    source.selected.clear();
                  else
                    source.selected.addAll(visible.map(key));
                }),
                child: const Text('全选'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final filter in const {
                'all': '全部',
                'video': '视频',
                'image': '图片',
              }.entries)
                ChoiceChip(
                  label: Text(filter.value),
                  selected: mediaFilter == filter.key,
                  onSelected: (_) => setState(() {
                    mediaFilter = filter.key;
                    for (final pane in panes) {
                      pane.selected.clear();
                    }
                  }),
                ),
              if (source.selected.length == 1 &&
                  source.rows.any(
                    (r) => source.selected.contains(key(r)) && isMediaRow(r),
                  ))
                TextButton.icon(
                  onPressed: working ? null : () => previewSelection(source),
                  icon: const Icon(Icons.visibility_outlined),
                  label: const Text('预览'),
                ),
            ],
          ),
        ),
        Expanded(
          child: expanded
              ? pane(active)
              : Row(
                  children: [
                    Expanded(child: pane(0)),
                    const VerticalDivider(width: 1),
                    Expanded(child: pane(1)),
                  ],
                ),
        ),
        if (working) const LinearProgressIndicator(),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: working || source.selected.isEmpty
                      ? null
                      : () => operate(false),
                  icon: const Icon(Icons.copy, size: 18),
                  label: Text(
                    '$label · ${source.selected.length} 项 → ${target.label}',
                  ),
                ),
                if (localCopy || cloudCopy || archiveCopy)
                  OutlinedButton(
                    onPressed:
                        working ||
                            source.selected.isEmpty ||
                            (archiveCopy && !source.canMoveArchive)
                        ? null
                        : () => operate(true),
                    child: Text(
                      archiveCopy && !source.canMoveArchive
                          ? '此压缩包仅支持复制'
                          : archiveCopy
                          ? '剪切到目标'
                          : '移动到目标',
                    ),
                  ),
                if (source.selected.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => source.selected.clear()),
                    child: const Text('取消选择'),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
