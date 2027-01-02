import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'file_provider.dart';
import 'extracted_files.dart';
import 'queue_store.dart';
import 'upload_api.dart';
import 'system_api.dart';
import 'media_types.dart';
import 'saf_documents.dart';

bool importUploadStarted(Map<String, dynamic> child) =>
    child['registration_id'] != null ||
    child['cipher_sha'] != null ||
    child['cloud_session'] != null ||
    child['promoted'] == true;

bool importUploadComplete(Map<String, dynamic> child) =>
    {'registered', 'deduplicated'}.contains(child['status']) &&
    child['organization_status'] == 'completed' &&
    child['receipt_needs_verification'] != true;

/// One journal per batch. A cut never removes an unverified or skipped source.
class FileTaskRunner {
  FileTaskRunner(
    this.store,
    this.save,
    this.api, {
    this.openProvider = providerForLocation,
    this.onPayloadBytes,
  });
  final QueueStore store;
  final void Function(Map<String, dynamic>, String) save;
  final TransferApi api;
  final void Function(String direction, int bytes)? onPayloadBytes;

  void _payload(FileProvider provider, String direction, int bytes) {
    if (provider is! LocalDocumentProvider && provider is! ExtractedFiles) {
      onPayloadBytes?.call(direction, bytes);
    }
  }

  final Future<FileProvider> Function(Map<String, dynamic>) openProvider;
  static const channel = MethodChannel('imagefind/saf');
  void check(UploadCancellationToken token) {
    if (token.isCancelled) throw const UploadPaused();
  }

  Future<String> digest(
    FileProvider provider,
    String path,
    UploadCancellationToken token,
  ) async =>
      (await sha256
              .bind(
                provider.read(path).map((b) {
                  check(token);
                  _payload(provider, 'Download', b.length);
                  return b;
                }),
              )
              .first)
          .toString();
  Future<void> run(
    Map<String, dynamic> row,
    UploadCancellationToken token,
  ) async {
    final sourceLocation = Map<String, dynamic>.from(row['file_source'] as Map),
        targetLocation = Map<String, dynamic>.from(row['file_target'] as Map);
    final source = await openProvider(sourceLocation);
    FileProvider? destination;
    token.onCancel(source.close);
    try {
      if (row['file_action'] == 'delete') {
        await deleteEntries(row, token, source);
        return;
      }
      if (targetLocation['connection_id'] == null &&
          targetLocation['local'] != true) {
        await importMedia(row, token, source, targetLocation);
        return;
      }
      destination = await openProvider(targetLocation);
      token.onCancel(destination.close);
      final targetRoot =
          '${targetLocation['local'] == true ? targetLocation['uri'] : targetLocation['path']}';
      final sameLocation =
          sourceLocation['connection_id'] == targetLocation['connection_id'] &&
          sourceLocation['local'] == targetLocation['local'];
      if (sameLocation &&
          row['move'] == true &&
          '${sourceLocation['local'] == true ? sourceLocation['uri'] : sourceLocation['path']}' ==
              targetRoot)
        throw StateError('来源和目标是同一个目录，请选择其他目标');
      if (row['file_plan'] == null) {
        save(row, 'enumerating');
        final plan = <Map<String, dynamic>>[];
        final seen = <String>{};
        Future<void> walk(Map<String, dynamic> entry, String relative) async {
          check(token);
          final path = entryPath(entry);
          if (!seen.add(path)) throw StateError('目录包含重复或循环条目');
          if (sameLocation && path == targetRoot)
            throw StateError('不能复制到自身或下级目录');
          final folder = entry['kind'] == 'folder';
          final stat = await source.stat(path);
          if (stat == null) throw StateError('来源已不存在：${entry['name']}');
          plan.add({
            ...entry,
            'source': path,
            'relative': relative,
            'validator':
                stat['validator'] ?? '${stat['size']}:${stat['modified']}',
          });
          if (folder) {
            for (final child in await source.list(path)) {
              await walk(
                child,
                relative.isEmpty
                    ? '${entry['name']}'
                    : '$relative/${entry['name']}',
              );
            }
          }
        }

        for (final entry in (row['file_entries'] as List)) {
          await walk(Map<String, dynamic>.from(entry as Map), '');
        }
        row['file_plan'] = plan;
        row['file_folders'] = {'': targetRoot};
        row['size'] = plan
            .where((e) => e['kind'] != 'folder')
            .fold<num>(0, (n, e) => n + (e['size'] as num? ?? 0));
        save(row, 'queued');
      }
      final plan = (row['file_plan'] as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      row['file_plan'] = plan;
      final folders = Map<String, dynamic>.from(row['file_folders'] as Map);
      row['file_folders'] = folders;
      final directory = await store.directory('${row['id']}');
      for (var index = 0; index < plan.length; index++) {
        final entry = plan[index];
        check(token);
        if (entry['committed'] == true || entry['skipped'] == true) continue;
        final parent = folders['${entry['relative']}']?.toString();
        if (parent == null) {
          entry['skipped'] = true;
          save(row, 'copying');
          continue;
        }
        final original = '${entry['name']}';
        String chosen = entry['final_name']?.toString() ?? original;
        if (entry['final_name'] == null) {
          var duplicate = await childNamed(destination, parent, chosen),
              number = 2;
          if (duplicate != null && row['conflict'] == 'skip') {
            entry['skipped'] = true;
            save(row, 'copying');
            continue;
          }
          final dot = original.lastIndexOf('.'),
              stem = dot > 0 ? original.substring(0, dot) : original,
              ext = dot > 0 ? original.substring(dot) : '';
          while (duplicate != null) {
            chosen = '$stem (${number++})$ext';
            duplicate = await childNamed(destination, parent, chosen);
          }
          entry['final_name'] = chosen;
          entry['target_parent'] = parent;
          save(row, 'copying');
        }
        if (entry['kind'] == 'folder') {
          final existing = await childNamed(destination, parent, chosen);
          if (existing != null && existing['kind'] != 'folder')
            throw StateError('目标目录已被其他文件占用');
          final created = existing == null
              ? await createFileTarget(destination, parent, chosen, true)
              : entryPath(existing);
          final relative = '${entry['relative']}'.isEmpty
              ? original
              : '${entry['relative']}/$original';
          folders[relative] = created;
          entry['target'] = created;
          entry['committed'] = true;
          save(row, 'copying');
          continue;
        }
        final payload = File('${directory.path}/file_$index');
        if (entry['sha256'] == null || !await payload.exists()) {
          final declared = (entry['size'] as num?)?.toInt() ?? 0;
          final free = await channel.invokeMethod<num>('storageSpace');
          if (free != null && free < declared * 3 + 32 * 1024 * 1024)
            throw FileSystemException('暂存空间不足，源文件已保留');
          save(row, 'preparing');
          final partial = File('${payload.path}.part');
          final sink = partial.openWrite();
          var size = 0;
          var sample = DateTime.now();
          try {
            await for (final bytes in source.read('${entry['source']}')) {
              check(token);
              sink.add(bytes);
              _payload(source, 'Download', bytes.length);
              size += bytes.length;
              if (DateTime.now().difference(sample).inMilliseconds >= 1000) {
                row['preparation_done'] = size;
                save(row, 'preparing');
                sample = DateTime.now();
              }
            }
            await sink.flush();
          } finally {
            await sink.close();
          }
          if (declared > 0 && declared != size)
            throw StateError('原文件大小已变化，源文件已保留');
          await partial.rename(payload.path);
          entry['sha256'] = (await sha256.bind(payload.openRead()).first)
              .toString();
          entry['actual_size'] = size;
          save(row, 'copying');
        }
        // A process may die after commit but before recording the returned URI.
        final already = await childNamed(destination, parent, chosen);
        if (already != null) {
          if (entry['commit_started'] != true ||
              await digest(destination, entryPath(already), token) !=
                  entry['sha256'])
            throw StateError('目标同名文件已变化，保留来源并停止此项');
          entry['target'] = entryPath(already);
          entry['committed'] = true;
          save(row, 'copying');
          continue;
        }
        var temporary = entry['temporary']?.toString();
        if (temporary == null || await destination.stat(temporary) == null) {
          temporary = await createFileTarget(
            destination,
            parent,
            '.imagefind-${row['id']}-$index.part',
            false,
          );
          entry['temporary'] = temporary;
          save(row, 'copying');
        }
        save(row, 'copying');
        final payloadSize = (entry['actual_size'] as num).toInt();
        await destination.write(
          temporary,
          payload.openRead().map((b) {
            check(token);
            return b;
          }),
          payloadSize,
        );
        _payload(destination, 'Upload', payloadSize);
        check(token);
        save(row, 'verifying');
        if (await digest(destination, temporary, token) != entry['sha256'])
          throw StateError('目标内容校验失败，源文件已保留');
        entry['commit_started'] = true;
        save(row, 'committing');
        entry['target'] = await commitFileTarget(
          destination,
          temporary,
          parent,
          chosen,
        );
        entry['committed'] = true;
        save(row, 'copying');
        if (await payload.exists()) await payload.delete();
      }
      if (row['move'] == true) {
        for (final entry in plan.reversed) {
          check(token);
          if (entry['skipped'] == true ||
              entry['committed'] != true ||
              entry['source_deleted'] == true)
            continue;
          final path = '${entry['source']}';
          final current = await source.stat(path);
          if (current == null) {
            entry['source_deleted'] = true;
            save(row, 'deleting_source');
            continue;
          }
          if (entry['kind'] == 'folder') {
            if ((await source.list(path)).isNotEmpty) continue;
          } else {
            save(row, 'verifying');
            if (await digest(destination, '${entry['target']}', token) !=
                    entry['sha256'] ||
                await digest(source, path, token) != entry['sha256'])
              throw StateError('来源或目标已变化，停止删除并保留现有文件');
          }
          save(row, 'deleting_source');
          await source.delete(path, entry['kind'] == 'folder');
          entry['source_deleted'] = true;
          save(row, 'deleting_source');
        }
      }
      row['skipped_count'] = plan.where((e) => e['skipped'] == true).length;
      row['done'] = row['size'];
      save(row, 'completed');
    } finally {
      source.close();
      destination?.close();
    }
  }

  Future<void> importMedia(
    Map<String, dynamic> row,
    UploadCancellationToken token,
    FileProvider source,
    Map<String, dynamic> target,
  ) async {
    if (row['file_import_entries'] == null) {
      final entries = <Map<String, dynamic>>[];
      final folders = <String>[];
      Future<void> walk(
        Map<String, dynamic> entry,
        String prefix,
        int depth,
      ) async {
        check(token);
        if (depth > 128) throw StateError('目录层级过深');
        if (entry['kind'] == 'folder') {
          folders.add(entryPath(entry));
          for (final child in await source.list(entryPath(entry))) {
            await walk(
              child,
              prefix.isEmpty ? '${entry['name']}' : '$prefix/${entry['name']}',
              depth + 1,
            );
          }
        } else {
          entries.add({
            ...entry,
            'relativePath': prefix,
            'source': entryPath(entry),
          });
        }
      }

      for (final entry in row['file_entries'] as List) {
        await walk(Map<String, dynamic>.from(entry as Map), '', 0);
      }
      row['skipped_count'] = entries.where((e) => !isMediaRow(e)).length;
      row['file_import_folders'] = folders;
      row['file_import_entries'] = entries.where(isMediaRow).toList();
      row['size'] = entries
          .where(isMediaRow)
          .fold<num>(0, (total, e) => total + (e['size'] as num? ?? 0));
      save(row, 'preparing');
    }
    final entries = row['file_import_entries'] as List;
    if (entries.isEmpty) throw StateError('没有可导入的图片或视频');
    if (row['file_import_directories'] == null) {
      final response = await api.map(
        'direct-transfers/catalog/directories',
        method: 'POST',
        data: {
          'source_id': row['source_id'],
          'collection_id': target['collection_id'],
          'parent_id': target['parent_id'],
          'paths': entries.map((e) => '${e['relativePath']}').toSet().toList(),
        },
      );
      row['file_import_directories'] = response['directories'];
      save(row, 'preparing');
    }
    final children =
        row['file_import_manifest_ready'] == true &&
            row['file_import_incremental'] == true
        ? store.children('${row['id']}')
        : await reconcileImportManifest(row, token);
    for (final child in children.where(importUploadComplete)) {
      await discardImportPayload(child);
    }
    row['done'] = children.fold<num>(
      0,
      (n, c) =>
          n +
          (importUploadComplete(c)
              ? (c['size'] as num? ?? 0)
              : (c['done'] as num? ?? 0)),
    );
    row['failed_children'] = children
        .where((c) => c['status'] == 'failed')
        .length;
    if (!children.every(importUploadComplete)) {
      row['retry_at'] = DateTime.now().millisecondsSinceEpoch + 1000;
      // A failed file must not stop the remaining children or poison the parent.
      save(
        row,
        children.every(
              (c) => {
                'failed',
                'cancelled',
                'registered',
                'deduplicated',
              }.contains(c['status']),
            )
            ? 'partial_failed'
            : 'file_waiting',
      );
      return;
    }
    if (row['move'] == true) {
      final removed = (row['file_removed'] as List? ?? [])
          .cast<String>()
          .toSet();
      for (final child in children.whereType<Map<String, dynamic>>()) {
        check(token);
        final path = '${child['file_source_path']}';
        if (removed.contains(path)) continue;
        final proof = await api.map(
          'direct-transfers/${child['registration_id']}/verify-content',
          method: 'POST',
        );
        if (proof['verified'] != true || proof['sha256'] != child['plain_sha'])
          throw StateError('云端完整校验未通过，来源保留');
        if (await source.stat(path) != null) {
          if (await digest(source, path, token) != child['plain_sha'])
            throw StateError('源文件已变化，保留来源');
          await source.delete(path, false);
        }
        removed.add(path);
        row['file_removed'] = removed.toList();
        save(row, 'deleting_source');
      }
      for (final path in (row['file_import_folders'] as List? ?? []).reversed) {
        check(token);
        if (removed.contains('$path')) continue;
        if (await source.stat('$path') != null &&
            (await source.list('$path')).isEmpty) {
          await source.delete('$path', true);
          removed.add('$path');
          row['file_removed'] = removed.toList();
          save(row, 'deleting_source');
        }
      }
    }
    for (final child in children) {
      child['file_group_completed'] = true;
      store.put(child);
    }
    row['done'] = row['size'];
    save(row, 'completed');
  }

  Future<List<Map<String, dynamic>>> reconcileImportManifest(
    Map<String, dynamic> row, [
    UploadCancellationToken? cancellation,
  ]) async {
    final id = '${row['id']}';
    final entries = (row['file_import_entries'] as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    final token = cancellation ?? UploadCancellationToken();
    // IDs survive crashes, including partial runs of the legacy eager importer.
    final keys = [
      for (var i = 0; i < entries.length; i++)
        sha256.convert('$id:$i'.codeUnits).toString().substring(0, 48),
    ];
    row['file_children'] = keys;
    store.put(row);
    final cache = await store.directory(id);
    // Reclaim unstarted legacy payloads before admitting another upload.
    if (row['file_import_incremental'] != true) {
      for (var i = 0; i < keys.length; i++) {
        check(token);
        final child = store.get(keys[i]);
        if (child != null && importUploadStarted(child)) continue;
        if (child != null) {
          child['file_import_ready'] = false;
          store.put(child);
          await discardImportPayload(child);
        }
        final legacy = File('${cache.path}/import_$i');
        if (await legacy.exists()) await legacy.delete();
      }
      row['file_import_incremental'] = true;
      store.put(row);
    }
    // Persist the complete manifest before any file is staged. Children own
    // their execution permits and their original destination for their lifetime.
    final children = <Map<String, dynamic>>[];
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final directory =
          (row['file_import_directories'] as Map)['${entry['relativePath']}']
              as Map;
      var child = store.get(keys[index]);
      if (child == null) {
        child = {
          for (final field in [
            'server',
            'binding_id',
            'source_id',
            'cloud_account',
            'cloud_root_id',
            'cellular',
            'round_id',
            'client_account',
            'system_device_id',
          ])
            if (row.containsKey(field)) field: row[field],
          'id': keys[index],
          'kind': 'upload',
          'status': 'queued',
          'done': 0,
          'file_parent': id,
          'name': entry['name'],
          'size': entry['size'] ?? 0,
          'uri': entry['source'],
          'file_source_path': entry['source'],
          'file_import_source': row['file_source'],
          'relative_path': entry['relativePath'],
          'collection_id': directory['collection_id'],
          'collection_parent_id': directory['parent_id'],
          'move': false,
        };
      } else {
        child['file_import_source'] ??= row['file_source'];
        child['round_id'] ??= row['round_id'];
        for (final pair in {
          'name': entry['name'],
          'size': entry['size'] ?? 0,
          'uri': entry['source'],
          'file_source_path': entry['source'],
          'collection_id': directory['collection_id'],
          'collection_parent_id': directory['parent_id'],
          for (final field in [
            'server',
            'binding_id',
            'source_id',
            'cloud_account',
            'cloud_root_id',
            'cellular',
          ])
            field: row[field],
        }.entries) {
          child[pair.key] ??= pair.value;
        }
      }
      store.put(child);
      if (importUploadComplete(child)) await discardImportPayload(child);
      children.add(child);
    }
    row['file_import_manifest_ready'] = true;
    store.put(row);
    return children;
  }

  /// Called only after this child has acquired a file execution permit.
  Future<void> prepareImportChild(
    Map<String, dynamic> child,
    UploadCancellationToken token,
  ) async {
    if (child['file_import_source'] is! Map ||
        child['cipher_sha'] != null ||
        child['promoted'] == true)
      return;
    final previous = child['local_path']?.toString() ?? '';
    if (child['file_import_ready'] == true &&
        previous.isNotEmpty &&
        !previous.startsWith('/proc/self/fd/') &&
        await File(previous).exists())
      return;
    final provider = await openProvider(
      Map<String, dynamic>.from(child['file_import_source'] as Map),
    );
    token.onCancel(provider.close);
    final cache = await store.directory('${child['id']}');
    final prepared = File('${cache.path}/import');
    final partial = File('${cache.path}/import.part');
    try {
      check(token);
      for (final orphan in [prepared, partial]) {
        if (await orphan.exists()) await orphan.delete();
      }
      final declared = (child['size'] as num? ?? 0).toInt();
      final free = await channel.invokeMethod<num>('storageSpace');
      if (free != null && free < declared * 2 + 32 * 1024 * 1024) {
        throw const FileSystemException('暂存空间不足，无法准备当前文件；来源保留');
      }
      save(child, 'preparing');
      if (provider is LocalDocumentProvider) {
        final stager = PlatformDocumentStager();
        var staging = true;
        token.onCancel(() {
          if (staging) unawaited(stager.cancel('${child['id']}'));
        });
        try {
          await stager.stage(
            key: '${child['id']}',
            uri: '${child['uri']}',
            filename: '${child['name']}',
            requiredSpace: declared * 2 + 32 * 1024 * 1024,
            destinationPath: prepared.path,
          );
        } finally {
          staging = false;
        }
      } else {
        final sink = await partial.open(mode: FileMode.write);
        try {
          await for (final bytes in provider.read(
            '${child['file_source_path']}',
          )) {
            check(token);
            await sink.writeFrom(bytes);
            _payload(provider, 'Download', bytes.length);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        await partial.rename(prepared.path);
      }
      check(token);
      final size = await prepared.length();
      if (declared > 0 && size != declared)
        throw StateError('来源大小已变化，请重新读取目录；来源保留');
      final hash =
          (await sha256
                  .bind(
                    prepared.openRead().map((bytes) {
                      check(token);
                      return bytes;
                    }),
                  )
                  .first)
              .toString();
      if (importUploadStarted(child) &&
          child['plain_sha'] != null &&
          child['plain_sha'] != hash) {
        throw StateError('来源内容已变化，保留原上传断点，请核对原文件');
      }
      child['plain_sha'] = hash;
      child['size'] = size;
      child['local_path'] = prepared.path;
      child['file_import_ready'] = true;
      save(child, 'queued');
    } catch (_) {
      if (await prepared.exists()) await prepared.delete();
      rethrow;
    } finally {
      provider.close();
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<void> discardImportPayload(Map<String, dynamic> child) async {
    for (final path in [
      child['local_path'],
      child['cipher_path'],
    ].whereType<String>().toSet()) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> cleanup(Map<String, dynamic> row) async {
    final target = Map<String, dynamic>.from(row['file_target'] as Map? ?? {});
    final pending = (row['file_plan'] as List? ?? [])
        .where(
          (raw) =>
              (raw as Map)['committed'] != true && raw['temporary'] != null,
        )
        .toList();
    if (pending.isNotEmpty &&
        (target['connection_id'] != null || target['local'] == true)) {
      final provider = await openProvider(target);
      try {
        for (final raw in pending) {
          final entry = Map<String, dynamic>.from(raw as Map);
          if (entry['committed'] != true &&
              entry['temporary'] != null &&
              await provider.stat('${entry['temporary']}') != null)
            await provider.delete('${entry['temporary']}', false);
        }
      } finally {
        provider.close();
      }
    }
    // A killed preparation may not have published its upload child yet.
    for (final key in row['file_children'] as List? ?? []) {
      if (store.get('$key') != null) continue;
      final orphan = await store.directory('$key');
      if (await orphan.exists()) await orphan.delete(recursive: true);
    }
    final folder = await store.directory('${row['id']}');
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  Future<void> deleteEntries(
    Map<String, dynamic> row,
    UploadCancellationToken token,
    FileProvider source,
  ) async {
    if (row['file_delete_plan'] == null) {
      final plan = <Map<String, dynamic>>[], seen = <String>{};
      Future<void> walk(Map<String, dynamic> entry, int depth) async {
        check(token);
        if (depth > 128) throw StateError('目录层级过深');
        final path = entryPath(entry);
        if (!seen.add(path)) throw StateError('目录包含循环条目');
        if (entry['kind'] == 'folder') {
          for (final child in await source.list(path)) {
            await walk(child, depth + 1);
          }
        }
        plan.add({...entry, 'source': path});
      }

      for (final entry in row['file_entries'] as List) {
        await walk(Map<String, dynamic>.from(entry as Map), 0);
      }
      row['file_delete_plan'] = plan;
      save(row, 'queued');
    }
    final plan = (row['file_delete_plan'] as List)
        .map((r) => Map<String, dynamic>.from(r as Map))
        .toList();
    row['file_delete_plan'] = plan;
    for (final entry in plan) {
      check(token);
      if (entry['deleted'] == true) continue;
      final path = '${entry['source']}';
      if (await source.stat(path) != null) {
        if (entry['kind'] == 'folder' && (await source.list(path)).isNotEmpty)
          throw StateError('目录中出现新文件，已停止删除剩余内容');
        save(row, 'deleting_source');
        await source.delete(path, entry['kind'] == 'folder');
      }
      entry['deleted'] = true;
      save(row, 'deleting_source');
    }
    save(row, 'completed');
  }
}
