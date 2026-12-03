import 'media_deletion_dialog.dart';
import 'file_preview.dart';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'file_provider.dart';
import 'file_connections_screen.dart';
import 'media_types.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'saf_documents.dart';
import 'system_api.dart';

part 'dual_pane_tools.dart';

typedef PaneAction =
    Future<void> Function(
      List<Map<String, dynamic>>,
      Map<String, dynamic>,
      bool,
    );

class PaneLocation {
  PaneLocation({required this.local});
  bool local;
  String? uri, collection, parent, archiveId, connectionId, connectionIdentity;
  String remotePath = '/', connectionName = '', query = '', sort = 'name';
  bool descending = false;
  List<Map<String, dynamic>>? searchRows;
  bool canMoveArchive = false;
  String archivePath = '', archiveName = '';
  String label = '根目录';
  String pathLabel = '';
  final history = <Map<String, dynamic>>[];
  final selected = <String>{};
  List<Map<String, dynamic>> rows = [];
  final scroll = ScrollController();
  bool loading = false;
  bool parentKnown = false;
  String? parentUri;
  String? error;
  int generation = 0;
  Map<String, dynamic> get location => {
    'connection_id': connectionId,
    'connection_identity': connectionIdentity,
    'path': remotePath,
    'connection_name': connectionName,
    'query': query,
    'sort': sort,
    'descending': descending,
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
    parentKnown = false;
    parentUri = null;
    connectionId = value['connection_id'] as String?;
    connectionIdentity = value['connection_identity'] as String?;
    remotePath = '${value['path'] ?? '/'}';
    connectionName = '${value['connection_name'] ?? ''}';
    query = '${value['query'] ?? ''}';
    sort = '${value['sort'] ?? 'name'}';
    descending = value['descending'] == true;
    searchRows = null;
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
    this.onFileOperation,
    required this.onSetup,
    required this.onDestinationChanged,
    required this.onCollectionOperation,
    this.onBackStateChanged,
    this.previewPolicy = false,
    this.previewNetwork = '',
    this.setupMessage = '尚未绑定媒体库，请先设置连接',
  });
  final TransferApi api;
  final bool previewPolicy;
  final String previewNetwork;
  final String sourceId;
  final PaneAction onTransfer;
  final Future<String> Function(Map<String, dynamic>)? onFileOperation;
  final Future<void> Function(Map<String, dynamic>) onCollectionOperation;
  final VoidCallback onSetup;
  final String setupMessage;
  final VoidCallback? onBackStateChanged;
  final ValueChanged<Map<String, dynamic>> onDestinationChanged;
  @override
  State<DualPaneBrowser> createState() => DualPaneBrowserState();
}

class DualPaneBrowserState extends State<DualPaneBrowser> {
  static const channel = MethodChannel('imagefind/saf');
  final panes = [PaneLocation(local: true), PaneLocation(local: false)];
  int active = 0;
  String mediaFilter = 'all';
  Map<String, dynamic>? clipboardSource;
  List<Map<String, dynamic>> clipboardRows = [];
  bool clipboardCut = false;
  String pasteConflict = "rename";
  String? clipboardTaskId;
  void repaint(VoidCallback change) {
    setState(change);
    notifyBackState();
  }

  bool? lastBackState;
  void notifyBackState() {
    if (lastBackState == canHandleBack) return;
    lastBackState = canHandleBack;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onBackStateChanged?.call();
    });
  }

  bool canGoUp(PaneLocation p) =>
      p.archiveId != null ||
      p.history.isNotEmpty ||
      p.connectionId != null && p.remotePath != '/' ||
      !p.local && p.connectionId == null && p.collection != null ||
      p.local && p.uri != null && (!p.parentKnown || p.parentUri != null);
  bool get canHandleBack {
    final p = panes[active];
    return p.selected.isNotEmpty || p.query.isNotEmpty || canGoUp(p);
  }

  bool handlingBack = false;
  Future<void> handleBack() async {
    if (handlingBack || working) return;
    handlingBack = true;
    final p = panes[active];
    try {
      if (p.selected.isNotEmpty) {
        setState(() => p.selected.clear());
      } else if (p.query.isNotEmpty) {
        setState(() {
          p.query = '';
          p.searchRows = null;
        });
        await persist();
        await load(p);
      } else {
        await back(p);
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(errorMessage(e))));
    } finally {
      handlingBack = false;
      notifyBackState();
    }
  }

  bool? singlePane;
  bool working = false;
  bool get expanded => singlePane ?? MediaQuery.sizeOf(context).width < 720;
  set expanded(bool value) => singlePane = value;
  String get storageKey => 'dual_panes:v2';
  @override
  void initState() {
    super.initState();
    restore();
  }

  @override
  void didUpdateWidget(covariant DualPaneBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceId != widget.sourceId ||
        oldWidget.api.root != widget.api.root) {
      for (final pane in panes.where(
        (p) => !p.local && p.connectionId == null,
      )) {
        pane.history.clear();
        pane.restore({'local': false});
        unawaited(load(pane));
      }
    }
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
      final raw =
          await TransferApi.storage.read(key: storageKey) ??
          await TransferApi.storage.read(
            key: 'dual_panes:${widget.api.root}:${widget.sourceId}',
          );
      if (raw != null) {
        final saved = jsonDecode(raw) as List;
        for (var i = 0; i < 2; i++) {
          panes[i].restore(Map<String, dynamic>.from(saved[i]));
          panes[i].history.addAll(
            (saved[i]['history'] as List? ?? []).map(
              (v) => Map<String, dynamic>.from(v as Map),
            ),
          );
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
    value: jsonEncode(
      panes.map((p) => {...p.location, 'history': p.history}).toList(),
    ),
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
    notifyBackState();
    final generation = ++pane.generation;
    if (!pane.local && pane.connectionId == null)
      widget.onDestinationChanged(pane.location);
    if (mounted)
      setState(() {
        pane.loading = true;
        pane.error = null;
      });
    try {
      if (pane.local && pane.uri != null && pane.archiveId == null) {
        pane.parentKnown = false;
        try {
          pane.parentUri = await channel.invokeMethod<String>(
            'documentParent',
            {'uri': pane.uri},
          );
          pane.parentKnown = true;
        } on PlatformException {
          // Some document providers cannot resolve parents. Existing history
          // still works; a failed parent lookup must not hide readable files.
          pane.parentUri = null;
        }
      }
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
          : pane.connectionId != null
          ? await networkRows(pane)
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
          notifyBackState();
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
    } else if (pane.connectionId != null) {
      pane.remotePath = cleanRemotePath('${row['path']}');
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
    if (!{'image', 'video'}.contains(selected['kind']))
      throw StateError('此类文件可复制后打开，暂不支持直接预览');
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
    if (pane.history.isEmpty) {
      if (pane.archiveId != null) {
        if (pane.archivePath.isNotEmpty) {
          pane.archivePath = parentPath(
            '/${pane.archivePath}',
          ).replaceFirst(RegExp(r'^/'), '');
        } else {
          pane.archiveId = null;
          pane.archivePath = '';
          pane.archiveName = '';
        }
        await load(pane);
        await persist();
      } else if (!pane.local &&
          pane.connectionId == null &&
          pane.collection != null) {
        if (pane.parent != null) {
          final result = await widget.api.map(
            'collections/${pane.collection}/directory?parent_id=${Uri.encodeComponent(pane.parent!)}',
          );
          final crumbs = (result['breadcrumbs'] as List? ?? []);
          pane.parent = crumbs.length > 1
              ? '${(crumbs[crumbs.length - 2] as Map)['id']}'
              : null;
        } else {
          pane.collection = null;
        }
        pane.label = pane.parent == null
            ? (pane.collection == null ? '根目录' : '合集')
            : '上级目录';
        pane.pathLabel = pane.collection == null ? '' : pane.label;
        await load(pane);
        await persist();
      } else if (pane.connectionId != null && pane.remotePath != '/') {
        pane.remotePath = parentPath(pane.remotePath);
        pane.label = pane.remotePath;
        await load(pane);
        await persist();
      } else if (pane.local && pane.uri != null) {
        final parent = await channel.invokeMethod<String>('documentParent', {
          'uri': pane.uri,
        });
        if (parent != null) {
          pane.uri = parent;
          pane.label = '本机目录';
          await load(pane);
          await persist();
        }
      }
      return;
    }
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
      final children = pane.connectionId != null
          ? await (() async {
              final provider = await providerForLocation(pane.location);
              try {
                return await provider.list(entryPath(row));
              } finally {
                provider.close();
              }
            })()
          : pane.local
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

  Future<void> operate(
    bool move, {
    Map<String, dynamic>? savedSource,
    List<Map<String, dynamic>>? savedRows,
  }) async {
    if (working) return;
    final liveSource = panes[active];
    final liveTarget = savedSource == null ? panes[1 - active] : panes[active];
    final selected =
        (jsonDecode(
                  jsonEncode(
                    savedRows ??
                        liveSource.rows
                            .where((r) => liveSource.selected.contains(key(r)))
                            .toList(),
                  ),
                )
                as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
    if (selected.isEmpty) return;
    final source = PaneLocation(
      local: (savedSource ?? liveSource.location)['local'] == true,
    )..restore(Map<String, dynamic>.from(savedSource ?? liveSource.location));
    final target = PaneLocation(local: liveTarget.local)
      ..restore(Map<String, dynamic>.from(liveTarget.location));
    setState(() => working = true);
    try {
      if (target.local && target.uri == null) {
        await chooseLocal(target);
        if (target.uri == null) return;
        liveTarget.restore(target.location);
        await persist();
      }
      if (!target.local &&
          target.connectionId == null &&
          widget.sourceId.isEmpty) {
        widget.onSetup();
        return;
      }
      if (target.archiveId != null) throw StateError('暂不支持向压缩包内粘贴，请在目标栏返回本机目录');
      if (source.archiveId == null &&
          (source.connectionId != null ||
              target.connectionId != null ||
              source.local && target.local ||
              widget.onFileOperation != null &&
                  (source.local || target.local))) {
        if (widget.onFileOperation == null) throw StateError('文件任务不可用');
        final entries = source.connectionId == null && !source.local
            ? selected
                  .map(
                    (r) => {
                      ...r,
                      'path': libraryReference(r, source.location),
                      if (isDirectoryRow(r)) 'kind': 'folder',
                    },
                  )
                  .toList()
            : selected;
        final confirmed = await confirmPaste(
          target,
          entries,
          move,
          sourceLocation: source.location,
        );
        if (!confirmed) return;
        clipboardTaskId = await widget.onFileOperation!({
          'file_source': {
            ...source.location,
            'source_id': widget.sourceId,
            'server': widget.api.root,
          },
          'file_target': {
            ...target.location,
            'source_id': widget.sourceId,
            'server': widget.api.root,
          },
          'file_entries': entries,
          'move': move,
          'conflict': pasteConflict,
        });
      } else if (source.archiveId != null) {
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
      clipboardSource = null;
      clipboardRows = [];
      clipboardTaskId = null;
      for (final pane in panes) {
        pane.selected.clear();
      }
      await Future.wait(panes.map(load));
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      source.scroll.dispose();
      target.scroll.dispose();
      if (mounted) setState(() => working = false);
    }
  }

  String locationName(PaneLocation pane) => pane.connectionId != null
      ? pane.connectionName
      : pane.local
      ? '本机'
      : '媒体库';
  String entryMetadata(Map<String, dynamic> row) {
    final kind = switch (row['kind']) {
      'folder' || 'directory' || 'collection' || 'group' => '文件夹',
      'image' => '图片',
      'video' => '视频',
      'archive' => '压缩包',
      _ => '文件',
    };
    final size = row['size_bytes'] ?? row['size'];
    var value = size is num ? size.toDouble() : 0.0;
    var unit = 0;
    while (value >= 1024 && unit < 4) {
      value /= 1024;
      unit++;
    }
    final amount =
        '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${['B', 'KB', 'MB', 'GB', 'TB'][unit]}';
    return [kind, if (size is num && !isDirectoryRow(row)) amount].join(' · ');
  }

  Widget pane(int index) {
    final p = panes[index];
    final visibleRows =
        (p.searchRows ?? p.rows)
            .where(
              (r) =>
                  mediaFilter == 'all' ||
                  isDirectoryRow(r) ||
                  r['kind'] == mediaFilter,
            )
            .where(
              (r) =>
                  p.query.isEmpty ||
                  '${r['name']}'.toLowerCase().contains(p.query.toLowerCase()),
            )
            .toList()
          ..sort((a, b) => compareRows(p, a, b));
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
                      if (value.startsWith('pane:')) {
                        repaint(() => active = int.parse(value.substring(5)));
                        return;
                      }
                      setState(() => active = index);
                      if (value == 'network') {
                        final connection = await Navigator.push<FileConnection>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const FileConnectionsScreen(),
                          ),
                        );
                        if (connection != null && mounted) {
                          p.history.clear();
                          p.restore({
                            'local': false,
                            'connection_id': connection.id,
                            'connection_identity': connection.identity,
                            'connection_name': connection.name,
                            'path': connection.initialPath,
                            'label': connection.initialPath,
                          });
                          await persist();
                          await load(p);
                        }
                      } else if (value == 'local') {
                        await chooseLocal(p);
                      } else {
                        p.history.clear();
                        p.restore({'local': false});
                        await persist();
                        await load(p);
                      }
                    },
                    itemBuilder: (_) => [
                      for (var other = 0; other < panes.length; other++)
                        PopupMenuItem(
                          key: ValueKey('pane-location-$other'),
                          value: 'pane:$other',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(locationName(panes[other])),
                              Text(
                                panes[other].label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'local',
                        child: Text('授权本机目录'),
                      ),
                      const PopupMenuItem(
                        value: 'network',
                        child: Text('网络连接'),
                      ),
                      const PopupMenuItem(value: 'cloud', child: Text('系统媒体库')),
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
                              locationName(p),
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
                PopupMenuButton<String>(
                  tooltip: '本栏工具',
                  onSelected: (action) => paneAction(p, action),
                  itemBuilder: (_) => [
                    if (p.rows.isNotEmpty)
                      const PopupMenuItem(value: 'search', child: Text('搜索')),
                    if (p.rows.isNotEmpty)
                      const PopupMenuItem(value: 'sort', child: Text('排序')),
                    const PopupMenuItem(
                      value: 'address',
                      child: Text('粘贴路径打开'),
                    ),
                    if (p.uri != null ||
                        p.connectionId != null ||
                        !p.local && widget.sourceId.isNotEmpty)
                      const PopupMenuItem(
                        value: 'mkdir',
                        child: Text('新建目录 / 分组'),
                      ),
                    if (p.rows.isNotEmpty)
                      const PopupMenuItem(
                        value: 'select_all',
                        child: Text('全选'),
                      ),
                    const PopupMenuItem(value: 'refresh', child: Text('刷新')),
                    PopupMenuItem(
                      value: 'expand',
                      child: Text(expanded ? '切换双栏' : '切换单栏'),
                    ),
                  ],
                ),
                if (canGoUp(p))
                  IconButton(
                    tooltip: '上一级',
                    onPressed: !canGoUp(p)
                        ? null
                        : () async {
                            active = index;
                            try {
                              await back(p);
                            } catch (e) {
                              if (mounted)
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(errorMessage(e))),
                                );
                            }
                            notifyBackState();
                          },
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
                p.pathLabel.isEmpty ? p.label : p.pathLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            subtitle: Text(
              '${p.rows.length} 项${p.selected.isEmpty ? '' : ' · 已选 ${p.selected.length}'}',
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
                : !p.local && p.connectionId == null && widget.sourceId.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.setupMessage,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: widget.onSetup,
                            child: const Text('设置连接'),
                          ),
                        ],
                      ),
                    ),
                  )
                : visibleRows.isEmpty
                ? const Center(
                    child: Text('此目录为空', textAlign: TextAlign.center),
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
                            if (p.selected.isNotEmpty) {
                              setState(
                                () => checked
                                    ? p.selected.remove(id)
                                    : p.selected.add(id),
                              );
                            } else if (row['kind'] == 'archive' &&
                                p.local &&
                                p.archiveId == null) {
                              openArchive(p, row);
                            } else if (folder) {
                              navigate(p, row);
                            } else {
                              openEntry(p, row);
                            }
                          },
                          onLongPress: () => setState(() {
                            active = index;
                            p.selected.add(id);
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                if (p.selected.isNotEmpty)
                                  Checkbox(
                                    value: checked,
                                    onChanged: (_) => setState(() {
                                      active = index;
                                      checked
                                          ? p.selected.remove(id)
                                          : p.selected.add(id);
                                    }),
                                  )
                                else
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: folder
                                        ? const Icon(
                                            Icons.folder_outlined,
                                            size: 24,
                                          )
                                        : FilePreview(
                                            key: ValueKey(
                                              '${widget.api.root}:${widget.previewPolicy}:${widget.previewNetwork}:${p.location}:${row['uri'] ?? row['path'] ?? row['id']}:${row['modified']}',
                                            ),
                                            api: widget.api,
                                            location: p.location,
                                            row: row,
                                            fallback: folder
                                                ? Icons.folder_outlined
                                                : row['kind'] == 'image'
                                                ? Icons.image_outlined
                                                : row['kind'] == 'archive'
                                                ? Icons.folder_zip_outlined
                                                : row['kind'] == 'video'
                                                ? Icons.video_file_outlined
                                                : Icons
                                                      .insert_drive_file_outlined,
                                          ),
                                  ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${row['name']}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodyMedium,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        entryMetadata(row),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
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
    notifyBackState();
    final source = panes[active];
    return Column(
      children: [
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
        if (source.selected.isNotEmpty)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已选 ${selectionSummary(selectedRows(source))}',
                        ),
                      ),
                      IconButton(
                        tooltip: '全选文件',
                        icon: const Icon(Icons.select_all),
                        onPressed: () => paneAction(source, 'select_all'),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: working ? null : () => copySelection(false),
                        icon: const Icon(Icons.copy),
                        label: const Text('复制'),
                      ),
                      OutlinedButton.icon(
                        onPressed:
                            working ||
                                source.archiveId != null &&
                                    !source.canMoveArchive
                            ? null
                            : () => copySelection(true),
                        icon: const Icon(Icons.content_cut),
                        label: const Text('剪切'),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '所选项操作',
                        onSelected: (a) => selectionAction(source, a),
                        itemBuilder: (_) => [
                          if (source.selected.length == 1)
                            const PopupMenuItem(
                              value: 'open',
                              child: Text('打开方式'),
                            ),
                          if (source.selected.length == 1)
                            const PopupMenuItem(
                              value: 'rename',
                              child: Text('重命名'),
                            ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('删除 / 移出合集'),
                          ),
                          const PopupMenuItem(
                            value: 'path',
                            child: Text('复制路径'),
                          ),
                          const PopupMenuItem(value: 'all', child: Text('全选')),
                        ],
                      ),
                      TextButton(
                        onPressed: () => setState(source.selected.clear),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        if (clipboardSource != null)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${clipboardCut ? '移动' : '复制'} ${selectionSummary(clipboardRows)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    '来源：${clipboardSource!['path_label'] == null || clipboardSource!['path_label'] == '' ? clipboardSource!['label'] : clipboardSource!['path_label']}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '目标：${source.pathLabel.isEmpty ? source.label : source.pathLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      IconButton(
                        tooltip: '取消粘贴',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() {
                          clipboardSource = null;
                          clipboardRows = [];
                        }),
                      ),
                      IconButton(
                        tooltip: expanded ? '展开来源与目标' : '收起来源',
                        icon: Icon(
                          expanded
                              ? Icons.vertical_split_outlined
                              : Icons.view_agenda_outlined,
                        ),
                        onPressed: () => repaint(() => expanded = !expanded),
                      ),
                      FilledButton(
                        onPressed: working ? null : paste,
                        child: const Text('粘贴'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
