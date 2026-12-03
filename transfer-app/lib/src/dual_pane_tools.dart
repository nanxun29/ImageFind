part of 'dual_pane.dart';

extension PaneTools on DualPaneBrowserState {
  String selectionSummary(List<Map<String, dynamic>> rows) {
    final size = rows
        .where((r) => !isDirectoryRow(r))
        .fold<num>(
          0,
          (n, r) => n + (r['size'] as num? ?? r['size_bytes'] as num? ?? 0),
        );
    final value = size >= 1073741824
        ? '${(size / 1073741824).toStringAsFixed(1)} GB'
        : size >= 1048576
        ? '${(size / 1048576).toStringAsFixed(1)} MB'
        : size >= 1024
        ? '${(size / 1024).toStringAsFixed(1)} KB'
        : '$size B';
    return '${rows.length} 项 · ${rows.any(isDirectoryRow) ? '已知文件 ' : ''}$value';
  }

  Future<List<Map<String, dynamic>>> networkRows(PaneLocation pane) async {
    final provider = await providerForLocation(pane.location);
    try {
      return await provider.list(pane.remotePath);
    } finally {
      provider.close();
    }
  }

  int compareRows(
    PaneLocation pane,
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    final folders = (isDirectoryRow(a) ? 0 : 1).compareTo(
      isDirectoryRow(b) ? 0 : 1,
    );
    if (folders != 0) return folders;
    int natural(String x, String y) {
      final pattern = RegExp(r'\d+|\D+');
      final left = pattern
              .allMatches(x.toLowerCase())
              .map((m) => m[0]!)
              .toList(),
          right = pattern
              .allMatches(y.toLowerCase())
              .map((m) => m[0]!)
              .toList();
      for (var i = 0; i < left.length && i < right.length; i++) {
        final l = BigInt.tryParse(left[i]), r = BigInt.tryParse(right[i]);
        final n = l != null && r != null
            ? l.compareTo(r)
            : left[i].compareTo(right[i]);
        if (n != 0) return n;
      }
      return left.length.compareTo(right.length);
    }

    final order = switch (pane.sort) {
      'size' => ((a['size'] ?? a['size_bytes'] ?? 0) as num).compareTo(
        (b['size'] ?? b['size_bytes'] ?? 0) as num,
      ),
      'modified' => fileModified(a).compareTo(fileModified(b)),
      'type' => '${a['kind']}'.compareTo('${b['kind']}'),
      _ => natural('${a['name']}', '${b['name']}'),
    };
    return pane.descending ? -order : order;
  }

  List<Map<String, dynamic>> selectedRows(PaneLocation pane) =>
      (pane.searchRows ?? pane.rows)
          .where((row) => pane.selected.contains(key(row)))
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
  void copySelection(bool move) {
    final pane = panes[active];
    final rows = selectedRows(pane);
    if (rows.isEmpty) return;
    if (move &&
        !pane.local &&
        pane.connectionId == null &&
        pane.collection == null) {
      message('请先打开来源合集，再剪切其中的引用');
      return;
    }
    repaint(() {
      clipboardSource = {...pane.location, 'server': widget.api.root};
      clipboardRows = rows;
      clipboardCut = move;
      pane.selected.clear();
      active = 1 - active;
      panes[active].selected.clear();
    });
  }

  Future<void> paste() async {
    final snapshot = clipboardSource;
    if (snapshot == null) return;
    if (snapshot['local'] != true &&
        snapshot['connection_id'] == null &&
        snapshot['server'] != widget.api.root) {
      message('请连接剪贴板来源的媒体库后继续');
      return;
    }
    await operate(
      clipboardCut,
      savedSource: Map<String, dynamic>.from(snapshot),
      savedRows: clipboardRows
          .map((r) => Map<String, dynamic>.from(r))
          .toList(),
    );
  }

  void reconcileClipboard(List<Map<String, dynamic>> tasks) {
    if (!clipboardCut || clipboardSource == null || clipboardTaskId == null)
      return;
    final task = tasks.where((t) => t['id'] == clipboardTaskId).firstOrNull;
    if (task == null) return;
    final removed = <String>{};
    for (final raw in task['file_plan'] as List? ?? []) {
      final item = raw as Map;
      if (item['source_deleted'] == true) removed.add('${item['source']}');
    }
    removed.addAll((task['file_removed'] as List? ?? []).map((p) => '$p'));
    final next = clipboardRows
        .where(
          (r) => !removed.contains(
            clipboardSource!['local'] != true &&
                    clipboardSource!['connection_id'] == null
                ? libraryReference(r, clipboardSource!)
                : entryPath(r),
          ),
        )
        .toList();
    if (next.length != clipboardRows.length && mounted)
      repaint(() {
        clipboardRows = next;
        if (next.isEmpty) {
          clipboardSource = null;
          clipboardTaskId = null;
        }
      });
  }

  void message(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> askText(
    String title, {
    String value = '',
    bool paste = false,
    bool allowEmpty = false,
  }) async {
    final controller = TextEditingController(text: value);
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: title,
            suffixIcon: paste
                ? IconButton(
                    tooltip: '从剪贴板粘贴',
                    icon: const Icon(Icons.content_paste),
                    onPressed: () async {
                      controller.text =
                          (await Clipboard.getData('text/plain'))?.text ?? '';
                    },
                  )
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (allowEmpty || controller.text.trim().isNotEmpty)
                Navigator.pop(dialog, controller.text.trim());
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    controller.dispose();
    return result;
  }

  Future<bool> confirmPaste(
    PaneLocation target,
    List<Map<String, dynamic>> entries,
    bool move, {
    Map<String, dynamic>? sourceLocation,
  }) async {
    String detail =
        '${entries.length} 项\n来源：${(sourceLocation ?? clipboardSource)?['label'] ?? '所选位置'}\n目标：${target.connectionId != null
            ? target.remotePath
            : target.pathLabel.isEmpty
            ? target.label
            : target.pathLabel}';
    if (!target.local && target.connectionId == null) {
      final snapshot =
          sourceLocation ?? clipboardSource ?? panes[active].location;
      final source = PaneLocation(local: snapshot['local'] == true)
        ..restore(snapshot);
      late List<Map<String, dynamic>> expandedRows;
      try {
        expandedRows = await expand(source, entries);
      } finally {
        source.scroll.dispose();
      }
      final media = expandedRows.where(isMediaRow).length;
      detail += '\n可导入 $media 项图片／视频，跳过 ${expandedRows.length - media} 项其他文件。';
      if (media == 0) throw StateError('没有可导入的图片或视频');
    }
    if (move) detail += '\n目标校验成功后才删除来源；跳过和失败项保留。';
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (dialog) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
              scrollable: true,
              title: Text(move ? '确认剪切粘贴' : '确认复制粘贴'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(detail),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: pasteConflict,
                    decoration: const InputDecoration(labelText: '遇到同名文件'),
                    items: const [
                      DropdownMenuItem(value: 'rename', child: Text('自动重命名')),
                      DropdownMenuItem(value: 'skip', child: Text('跳过')),
                    ],
                    onChanged: (v) => update(() => pasteConflict = v!),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('加入任务'),
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  Future<void> paneAction(PaneLocation pane, String action) async {
    try {
      if (action == 'refresh') {
        pane.searchRows = null;
        await load(pane);
        return;
      }
      if (action == 'expand') {
        repaint(() => expanded = !expanded);
        return;
      }
      if (action == 'select_all') {
        repaint(
          () => pane.selected.addAll(
            (pane.searchRows ?? pane.rows)
                .where(
                  (r) =>
                      pane.query.isEmpty ||
                      '${r['name']}'.toLowerCase().contains(
                        pane.query.toLowerCase(),
                      ),
                )
                .map(key),
          ),
        );
        return;
      }
      if (action == 'sort') {
        final sort = await showModalBottomSheet<String>(
          context: context,
          builder: (sheet) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in [
                  ('name', '名称'),
                  ('type', '类型'),
                  ('size', '大小'),
                  ('modified', '修改时间'),
                  ('direction', pane.descending ? '改为升序' : '改为降序'),
                ])
                  ListTile(
                    title: Text(option.$2),
                    trailing: pane.sort == option.$1
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(sheet, option.$1),
                  ),
              ],
            ),
          ),
        );
        if (sort != null) {
          repaint(() {
            if (sort == 'direction') {
              pane.descending = !pane.descending;
            } else {
              pane.sort = sort;
            }
          });
          await persist();
        }
        return;
      }
      if (action == 'search') {
        final text = await askText(
          '搜索文件名称',
          value: pane.query,
          allowEmpty: true,
        );
        if (text == null || !mounted) return;
        if (text.isEmpty) {
          repaint(() {
            pane.query = '';
            pane.searchRows = null;
          });
          await persist();
          return;
        }
        final recursive = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('搜索范围'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('当前目录'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('包含子目录'),
              ),
            ],
          ),
        );
        repaint(() {
          pane.query = text;
          pane.searchRows = null;
        });
        if (recursive == true && pane.archiveId == null) {
          final provider = await providerForLocation({
            ...pane.location,
            'source_id': widget.sourceId,
            'server': widget.api.root,
          });
          final generation = ++pane.generation;
          repaint(() => pane.loading = true);
          try {
            final all = <Map<String, dynamic>>[], visited = <String>{};
            Future<void> walk(String path) async {
              if (!mounted || pane.generation != generation) return;
              if (!visited.add(path)) return;
              for (final entry in await provider.list(path)) {
                all.add(entry);
                if (all.length > 10000)
                  throw StateError('搜索范围超过一万项，请进入子目录缩小范围');
                if (isDirectoryRow(entry)) await walk(entryPath(entry));
              }
            }

            await walk(
              pane.connectionId != null
                  ? pane.remotePath
                  : pane.local
                  ? pane.uri!
                  : libraryReference({
                      'kind': 'group',
                      'id': pane.parent,
                      'collection_id': pane.collection,
                    }, pane.location),
            );
            if (mounted && pane.generation == generation)
              repaint(() => pane.searchRows = all);
          } finally {
            provider.close();
            if (mounted && pane.generation == generation)
              repaint(() => pane.loading = false);
          }
        }
        await persist();
        return;
      }
      if (action == 'address') {
        final address = await askText('粘贴路径打开', paste: true);
        if (address == null) return;
        final uri = Uri.parse(address);
        if (uri.userInfo.isNotEmpty) throw StateError('账号密码请在连接设置中填写');
        if (address.startsWith('content://')) {
          await DualPaneBrowserState.channel.invokeListMethod(
            'browseDirectory',
            {'uri': address},
          );
          pane.history.add(pane.location);
          pane.restore({'local': true, 'uri': address, 'label': '本机目录'});
        } else if (pane.connectionId != null && !uri.hasScheme) {
          pane.history.add(pane.location);
          pane.remotePath = cleanRemotePath(address);
          pane.label = pane.remotePath;
        } else {
          final connections = await FileConnection.all();
          final selected = connections
              .where(
                (c) =>
                    c.url.host == uri.host &&
                    c.url.scheme == uri.scheme &&
                    (!uri.hasPort || c.url.port == uri.port),
              )
              .firstOrNull;
          if (selected == null) throw StateError('请先添加对应主机的连接，再粘贴此路径');
          var path = uri.path;
          if (selected.type == 'smb') {
            if (uri.pathSegments.isEmpty ||
                uri.pathSegments.first != selected.url.pathSegments.first)
              throw StateError('请先添加此 SMB 共享的连接');
            path = '/${uri.pathSegments.skip(1).join('/')}';
          } else if (selected.type == 'webdav') {
            final base = selected.url.path.replaceFirst(RegExp(r'/$'), '');
            if (!path.startsWith('$base/') && path != base)
              throw StateError('地址不在已配置的 WebDAV 根目录内');
            path = path.substring(base.length);
          }
          pane.history.add(pane.location);
          pane.restore({
            'local': false,
            'connection_id': selected.id,
            'connection_identity': selected.identity,
            'connection_name': selected.name,
            'path': cleanRemotePath(path),
            'label': path,
          });
        }
        await load(pane);
        await persist();
        return;
      }
      if (action == 'mkdir') {
        if (pane.archiveId != null) throw StateError('暂不支持在压缩包内新建目录');
        final name = await askText(
          pane.local || pane.connectionId != null ? '新建目录' : '新建分组',
        );
        if (name == null) return;
        if (!pane.local && pane.connectionId == null) {
          if (pane.collection == null) {
            await widget.api.map(
              'collections',
              method: 'POST',
              data: {'name': name},
            );
          } else {
            await widget.api.map(
              'collections/${pane.collection}/groups',
              method: 'POST',
              data: {'name': name, 'parent_id': pane.parent},
            );
          }
        } else {
          final provider = await providerForLocation(pane.location);
          try {
            await createFileTarget(
              provider,
              pane.connectionId != null ? pane.remotePath : pane.uri!,
              name,
              true,
            );
          } finally {
            provider.close();
          }
        }
        await load(pane);
        return;
      }
    } catch (e) {
      message('$e');
    }
  }

  Future<void> selectionAction(PaneLocation pane, String action) async {
    final rows = selectedRows(pane);
    if (rows.isEmpty) return;
    try {
      if (action == 'all') {
        await paneAction(pane, 'select_all');
        return;
      }
      if (action == 'open') {
        await openEntry(pane, rows.first, chooser: true);
        return;
      }
      if (action == 'path') {
        final connection = (await FileConnection.all())
            .where((c) => c.id == pane.connectionId)
            .firstOrNull;
        final paths = rows.map((r) {
          if (connection == null)
            return '${r['uri'] ?? r['path'] ?? pane.pathLabel}';
          return connection.url
              .replace(
                path: connection.type == 'webdav'
                    ? '${connection.url.path.replaceFirst(RegExp(r'/$'), '')}${r['path']}'
                    : connection.type == 'smb'
                    ? '/${connection.url.pathSegments.first}${r['path']}'
                    : '${r['path']}',
              )
              .toString();
        });
        await Clipboard.setData(ClipboardData(text: paths.join('\n')));
        message('路径已复制');
        return;
      }
      if (pane.archiveId != null) throw StateError('包内条目请使用复制或已支持的剪切操作');
      if (action == 'rename') {
        final row = rows.single;
        final name = await askText(
          pane.local || pane.connectionId != null ? '重命名' : '修改媒体库名称',
          value: '${row['name']}',
        );
        if (name == null) return;
        childPath('/', name);
        if (!pane.local && pane.connectionId == null) {
          final path = row['kind'] == 'collection'
              ? 'collections/${row['id']}'
              : row['kind'] == 'group'
              ? 'collections/${pane.collection}/groups/${row['item_id'] ?? row['id']}'
              : 'videos/${row['video_id'] ?? row['id']}/metadata';
          await widget.api.map(
            path,
            method: 'PATCH',
            data: isDirectoryRow(row) ? {'name': name} : {'title': name},
          );
        } else {
          final provider = await providerForLocation(pane.location);
          try {
            await provider.rename(
              entryPath(row),
              provider is LocalDocumentProvider
                  ? name
                  : childPath(parentPath(entryPath(row)), name),
            );
          } finally {
            provider.close();
          }
        }
        await load(pane);
        return;
      }
      if (action == 'delete') {
        final library = !pane.local && pane.connectionId == null;
        if (library) {
          if (pane.collection != null &&
              rows.every((r) => !isDirectoryRow(r))) {
            final mode = await showDialog<String>(
              context: context,
              builder: (d) => SimpleDialog(
                title: const Text('选择删除方式'),
                children: [
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(d, 'membership'),
                    child: const Text('仅移出当前合集'),
                  ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(d, 'media'),
                    child: const Text('从整个媒体库删除视频…'),
                  ),
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(d),
                    child: const Text('取消'),
                  ),
                ],
              ),
            );
            if (mode == null) return;
            if (mode == 'membership') {
              for (final row in rows) {
                await widget.api.map(
                  'collections/${pane.collection}/videos/${row['video_id'] ?? row['id']}',
                  method: 'DELETE',
                );
              }
              pane.selected.clear();
              await load(pane);
              return;
            }
          }
          if (!mounted) return;
          await showMediaDeletion(
            context,
            (method, path, data) =>
                widget.api.map(path, method: method, data: data),
            [
              for (final row in rows)
                {
                  'kind': row['kind'] == 'collection'
                      ? 'collection'
                      : row['kind'] == 'group'
                      ? 'group'
                      : 'video',
                  'id': row['kind'] == 'group'
                      ? row['item_id'] ?? row['id']
                      : row['video_id'] ?? row['id'],
                  if (row['kind'] == 'group') 'collection_id': pane.collection,
                },
            ],
          );
          pane.selected.clear();
          await Future.wait(panes.map(load));
          return;
        }
        final confirm = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(library ? '移除媒体库组织关系？' : '删除所选文件？'),
            content: Text(
              library
                  ? '共 ${rows.length} 项。媒体原文件保留，删除分组会将子项提升至上层。'
                  : '共 ${rows.length} 项，目录及其中内容将删除。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: const Text('确认'),
              ),
            ],
          ),
        );
        if (confirm != true) return;
        if (library) {
          for (final row in rows) {
            final path = row['kind'] == 'collection'
                ? 'collections/${row['id']}'
                : row['kind'] == 'group'
                ? 'collections/${pane.collection}/groups/${row['item_id'] ?? row['id']}'
                : 'collections/${pane.collection}/videos/${row['video_id'] ?? row['id']}';
            await widget.api.map(path, method: 'DELETE');
          }
          await load(pane);
        } else {
          if (widget.onFileOperation == null) throw StateError('文件任务不可用');
          await widget.onFileOperation!({
            'file_action': 'delete',
            'file_source': pane.location,
            'file_target': pane.location,
            'file_entries': rows,
          });
        }
      }
    } catch (e) {
      message('$e');
    }
  }

  Future<void> openEntry(
    PaneLocation pane,
    Map<String, dynamic> row, {
    bool chooser = false,
  }) async {
    try {
      if (pane.archiveId != null) {
        pane.selected
          ..clear()
          ..add(key(row));
        await previewSelection(pane);
        return;
      }
      String uri;
      if (pane.local) {
        uri = '${row['uri']}';
      } else {
        final provider = await providerForLocation({
          ...pane.location,
          'source_id': widget.sourceId,
          'server': widget.api.root,
        });
        final directory = await Directory(
          '${(await getTemporaryDirectory()).path}/file_previews',
        ).create(recursive: true);
        final safe = '${row['name']}'.replaceAll(RegExp(r'[/\\\x00]'), '_');
        final target = File('${directory.path}/${taskId()}_$safe');
        try {
          final sink = target.openWrite();
          try {
            await sink.addStream(
              provider.read(
                pane.connectionId != null
                    ? entryPath(row)
                    : libraryReference(row, pane.location),
              ),
            );
          } finally {
            await sink.close();
          }
        } finally {
          provider.close();
        }
        uri = target.path;
      }
      await DualPaneBrowserState.channel.invokeMethod('mediaOpen', {
        'uri': uri,
        'name': row['name'],
        'chooser': chooser,
      });
    } catch (e) {
      message('打开失败：$e');
    }
  }
}
