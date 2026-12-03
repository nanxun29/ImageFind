part of 'worker.dart';

extension ArchiveWorker on TransferWorker {
  Future<void> runArchive(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    const native = MethodChannel('imagefind/saf');
    final id = row['id'] as String;
    token.onCancel(() => unawaited(stager.cancel(id)));
    final password = await TransferApi.storage.read(
      key: 'archive_password:${row['archive_id']}',
    );
    final args = {
      'archive_id': row['archive_id'],
      'key': id,
      'password': password,
    };
    if (row['archive_entries'] == null) {
      save(row, status: 'archive_extracting');
      final result = await native.invokeListMethod<dynamic>('archiveExtract', {
        ...args,
        'paths': row['archive_paths'],
        'media_only': row['target_local'] != true && row['file_target'] == null,
      });
      row['archive_entries'] = result ?? [];
      row['size'] = (result ?? []).fold<int>(
        0,
        (n, e) => n + ((e as Map)['size'] as num).toInt(),
      );
      row['archive_processed'] = <String>[];
      row['archive_remove'] = <String>[];
      row['archive_outputs'] = <Map<String, dynamic>>[];
      save(row);
    }
    final entries = (row['archive_entries'] as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    if ((row['file_target'] as Map?)?['connection_id'] != null) {
      final extracted = ExtractedFiles(entries);
      final cellular = row['cellular'] == true;
      row['file_source'] = {'local': true, 'uri': '/'};
      row['file_entries'] ??= await extracted.list('/');
      final cut = row['move'] == true;
      final runner = FileTaskRunner(
        store,
        (r, s) => save({
          ...r,
          'move': cut,
        }, status: s == 'completed' ? 'archive_rebuilding' : s),
        api,
        onPayloadBytes: (direction, bytes) =>
            _recordPayload(cellular, direction, bytes),
        openProvider: (location) async => location['connection_id'] == null
            ? extracted
            : await providerForLocation(location),
      );
      // Generic copy verifies every file. Only the archive engine may remove
      // source entries, after rechecking the original archive fingerprint.
      row['move'] = false;
      try {
        await runner.run(row, token);
      } finally {
        row['move'] = cut;
      }
      if (cut) {
        final destination = await providerForLocation(
          Map<String, dynamic>.from(row['file_target'] as Map),
        );
        final remove = <String>[];
        try {
          for (final raw in row['file_plan'] as List) {
            final entry = Map<String, dynamic>.from(raw as Map);
            if (entry['committed'] != true ||
                entry['skipped'] == true ||
                entry['kind'] == 'folder')
              continue;
            if (await runner.digest(destination, '${entry['target']}', token) !=
                entry['sha256'])
              throw StateError('目标内容已变化，原包保留');
            remove.add('${entry['source']}'.replaceFirst(RegExp(r'^/'), ''));
          }
          for (final folder in entries.where((e) => e['kind'] == 'folder')) {
            final path = '${folder['archive_path']}';
            final result = (row['file_plan'] as List)
                .whereType<Map>()
                .where((e) => e['source'] == '/$path')
                .firstOrNull;
            if (result?['committed'] != true || result?['skipped'] == true)
              continue;
            if (entries
                .where(
                  (e) =>
                      e['kind'] != 'folder' &&
                      '${e['archive_path']}'.startsWith('$path/'),
                )
                .every((e) => remove.contains(e['archive_path'])))
              remove.add(path);
          }
          if (remove.isNotEmpty) {
            save(row, status: 'archive_rebuilding');
            await native.invokeMapMethod<String, dynamic>('archiveCommit', {
              ...args,
              'paths': remove,
            });
          }
        } finally {
          destination.close();
        }
      }
      save(row, status: 'completed');
      return;
    }
    final processed = Set<String>.from(row['archive_processed'] as List? ?? []);
    final remove = Set<String>.from(row['archive_remove'] as List? ?? []);
    if (row['target_local'] == true) {
      for (var i = 0; i < entries.length; i++) {
        if (token.isCancelled) throw const UploadPaused();
        final entry = entries[i], path = '${entries[i]['archive_path']}';
        if (processed.contains(path)) continue;
        if (entry['kind'] == 'folder') {
          await native.invokeMethod<String>('createLocalDirectory', {
            'target': row['target_uri'],
            'path': path,
          });
        } else {
          final result = await native
              .invokeMapMethod<String, dynamic>('copyVideo', {
                'key': '${id}_$i',
                'uri': entry['uri'],
                'target': row['target_uri'],
                'name': entry['name'],
                'relativePath': entry['relativePath'],
                'move': false,
                'conflict': row['conflict'] ?? 'rename',
              });
          if (result?['skipped'] == true) {
            processed.add(path);
            row['archive_processed'] = processed.toList();
            row['skipped_count'] = (row['skipped_count'] as int? ?? 0) + 1;
            save(row);
            continue;
          }
        }
        if (entry['kind'] != 'folder') {
          // Re-reading through the same journal returns its verified output URI.
          final receipt = await native
              .invokeMapMethod<String, dynamic>('copyVideo', {
                'key': '${id}_$i',
                'uri': entry['uri'],
                'target': row['target_uri'],
                'name': entry['name'],
                'relativePath': entry['relativePath'],
                'move': false,
              });
          (row['archive_outputs'] as List).add({
            'uri': receipt?['uri'],
            'sha256': entry['sha256'],
          });
        }
        processed.add(path);
        if (entry['kind'] != 'folder') remove.add(path);
        row['done'] = (row['done'] as num? ?? 0) + (entry['size'] as num? ?? 0);
        row['archive_processed'] = processed.toList();
        row['archive_remove'] = remove.toList();
        save(row);
      }
      for (final folder in entries.where((e) => e['kind'] == 'folder')) {
        final path = '${folder['archive_path']}';
        if (entries
            .where(
              (e) =>
                  '${e['archive_path']}'.startsWith('$path/') &&
                  e['kind'] != 'folder',
            )
            .every((e) => remove.contains(e['archive_path'])))
          remove.add(path);
      }
    } else {
      if (row['archive_children'] == null) {
        final paths = entries
            .map((e) => '${e['relativePath']}')
            .toSet()
            .toList();
        final destinations = await api.map(
          'direct-transfers/catalog/directories',
          method: 'POST',
          data: {
            'source_id': row['source_id'],
            'collection_id': row['collection_id'],
            'parent_id': row['collection_parent_id'],
            'paths': paths,
          },
        );
        final children = <String>[];
        for (final entry in entries) {
          final childId = sha256
              .convert(utf8.encode('$id:${entry['archive_path']}'))
              .toString()
              .substring(0, 48);
          children.add(childId);
          if (store.get(childId) != null) continue;
          final target =
              (destinations['directories'] as Map)['${entry['relativePath']}']
                  as Map;
          store.put({
            ...row,
            'id': childId,
            'kind': 'upload',
            'status': 'queued',
            'done': 0,
            'archive_parent': id,
            'archive_entry_path': entry['archive_path'],
            'name': entry['name'],
            'size': entry['size'],
            'uri': entry['uri'],
            'local_path': entry['uri'],
            'plain_sha': entry['sha256'],
            'move': false,
            'collection_id': target['collection_id'],
            'collection_parent_id': target['parent_id'],
          });
        }
        row['archive_children'] = children;
        save(row);
      }
      final children = (row['archive_children'] as List)
          .map((id) => store.get('$id'))
          .toList();
      if (children.any(
        (c) =>
            c == null ||
            {'failed', 'cancelled', 'deleting'}.contains(c['status']),
      )) {
        throw StateError('包内部分任务失败或已删除，原包内容保留；可重试此批次');
      }
      if (children.any(
        (c) =>
            !successfulTransferStates.contains(c!['status']) ||
            c['organization_status'] != 'completed',
      )) {
        row['retry_at'] = DateTime.now().millisecondsSinceEpoch + 3000;
        save(row, status: 'archive_waiting');
        return;
      }
      for (final child in children.whereType<Map<String, dynamic>>()) {
        final path = '${child['archive_entry_path']}';
        if (row['move'] == true) {
          final proof = await api.map(
            'direct-transfers/${child['registration_id']}/verify-content',
            method: 'POST',
          );
          if (proof['verified'] != true ||
              proof['sha256'] != child['plain_sha'])
            throw StateError('远端校验未通过，原压缩包保留');
          remove.add(path);
          row['archive_remove'] = remove.toList();
          save(row);
        }
      }
      row['done'] = row['size'];
    }
    if (row['move'] == true && remove.isNotEmpty) {
      if (token.isCancelled) throw const UploadPaused();
      save(row, status: 'archive_rebuilding');
      await native.invokeMapMethod<String, dynamic>('archiveCommit', {
        ...args,
        'paths': remove.toList(),
        'target_proofs': row['archive_outputs'] ?? [],
      });
    }
    row['archive_remove'] = remove.toList();
    row['result_message'] = entries.isEmpty
        ? '没有可导入的媒体，原包保留'
        : row['move'] == true
        ? '已处理成功项；跳过项保留，原包备份保留在同目录'
        : '解压复制已完成，原包保持不变';
    for (final child in store.all().where((c) => c['archive_parent'] == id)) {
      child['archive_group_completed'] = true;
      store.put(child);
    }
    save(row, status: 'completed');
  }
}
