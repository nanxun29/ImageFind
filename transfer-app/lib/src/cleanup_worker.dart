part of 'worker.dart';

/// Only identifiers and proofs belong in this journal. Never copy a task payload:
/// upload sessions and provider locations may contain credentials or signed URLs.
bool _cleanupId(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9_-]{1,512}$').hasMatch(value);

class CleanupBlocked implements Exception {
  const CleanupBlocked(this.code);
  final String code;
}

/// TransferApi restores credentials on every request (including a refresh).
/// Enforce scope there too, so an account switch during an await cannot redirect GC.
class _CleanupApi extends TransferApi {
  _CleanupApi(this.expectedServer, this.expectedDevice, this.check);
  final String expectedServer, expectedDevice;
  final void Function() check;
  @override
  Future<bool> restore() async {
    final restored = await super.restore();
    check();
    if (!restored ||
        canonicalTaskServer(root) != expectedServer ||
        session['device_id'] != expectedDevice) {
      throw const CleanupBlocked('account');
    }
    return restored;
  }
}

extension CleanupWorker on TransferWorker {
  /// Build an allowlisted manifest without looking up any remote resource.
  Map<String, dynamic> cleanupManifest(Map<String, dynamic> row) {
    final id = '${row['id']}';
    final steps = <Map<String, dynamic>>[];
    final previous = row['status_before_delete'] ?? row['status'];
    final completed = {'registered', 'deduplicated'}.contains(previous);
    final server = canonicalTaskServer(row['server']);
    final scope = <String, dynamic>{
      'server': server,
      for (final key in [
        'cloud_account',
        'cloud_root_id',
        'system_device_id',
        'binding_id',
        'source_id',
      ])
        if (_cleanupId(row[key])) key: row[key],
    };
    if (row['kind'] == 'upload' && !completed) {
      final session = row['cloud_session'] as Map? ?? {};
      // A promotion, including an ambiguous move response, is never garbage.
      if (row['promoted'] == true || row['move_pending'] == true) {
        if (_cleanupId(row['registration_id']) &&
            _cleanupId(session['fileId']) &&
            RegExp(r'^[a-fA-F0-9]{64}$').hasMatch('${row['cipher_sha']}')) {
          steps.add({
            'kind': 'complete',
            'registration_id': row['registration_id'],
            'file_id': session['fileId'],
            'sha256': row['cipher_sha'],
          });
        }
      } else {
        if (_cleanupId(session['fileId'])) {
          final name = '${row['physical_key'] ?? ''}'.split('/').last;
          if (name.isNotEmpty && !name.contains(RegExp(r'[?:#\\]'))) {
            steps.add({
              'kind': 'cloud_temp',
              'file_id': session['fileId'],
              'name': name,
            });
          }
        }
        if (_cleanupId(row['registration_id'])) {
          steps.add({
            'kind': 'reservation',
            'registration_id': row['registration_id'],
          });
        }
      }
    }
    final target = row['file_target'] as Map?;
    if (target != null) {
      final location = <String, dynamic>{};
      if (target['local'] == true) {
        location['local'] = true;
      } else if (_cleanupId(target['connection_id']) &&
          RegExp(
            r'^[a-f0-9]{64}$',
          ).hasMatch('${target['connection_identity']}')) {
        location.addAll({
          'connection_id': target['connection_id'],
          'connection_identity': target['connection_identity'],
        });
      }
      var index = 0;
      for (final raw in row['file_plan'] as List? ?? []) {
        final entry = raw as Map;
        final name = '.imagefind-$id-$index.part';
        index++;
        if (entry['committed'] == true || entry['temporary'] is! String)
          continue;
        final path = entry['temporary'] as String;
        // Remote paths cannot be URLs. SAF content URIs are capability-free
        // document identifiers; do not retain the original location map.
        final safePath = location['local'] == true
            ? Uri.tryParse(path)?.scheme == 'content' && !path.contains('?')
            : path.startsWith('/') &&
                  !path.contains(RegExp(r'[?#]')) &&
                  !path.split('/').contains('..') &&
                  path.split('/').last == name;
        if (location.isNotEmpty && safePath) {
          steps.add({
            'kind': 'file_temp',
            'location': location,
            'path': path,
            'name': name,
            if (entry['actual_size'] is num) 'size': entry['actual_size'],
            if (RegExp(r'^[a-f0-9]{64}$').hasMatch('${entry['sha256']}'))
              'sha256': entry['sha256'],
          });
        } else {
          steps.add({'kind': 'blocked', 'code': 'legacy_identity'});
        }
      }
    }
    if (row['kind'] == 'local' || row['target_uri'] != null) {
      steps.add({
        'kind': 'native_journal',
        'key': '${row['id']}_${row['export_generation'] ?? 0}',
      });
    }
    return {
      'id': id,
      'scope': scope,
      'cellular': row['cellular'] == true,
      'steps': steps,
      'next': 0,
      'ready': false,
      'attempts': 0,
    };
  }

  Future<Directory> cleanupDirectory(String id) async {
    if (!_cleanupId(id) || id.length > 128)
      throw const CleanupBlocked('local_path');
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/direct_queue/$id');
  }

  Future<bool> _inside(String path, Directory directory) async {
    final root = (await directory.resolveSymbolicLinks()).replaceAll('\\', '/');
    final candidate = (await File(
      path,
    ).resolveSymbolicLinks()).replaceAll('\\', '/');
    return candidate.startsWith('$root/');
  }

  Future<void> _cleanLocal(Map<String, dynamic> row) async {
    final directory = await cleanupDirectory('${row['id']}');
    // Symlinks must never turn recursive cache removal into user-file deletion.
    if (await FileSystemEntity.type(directory.path, followLinks: false) ==
        FileSystemEntityType.link)
      throw const CleanupBlocked('local_path');
    if (row['kind'] == 'download' && row['download_path'] is String) {
      final file = File(row['download_path'] as String);
      if (await file.exists() &&
          await directory.exists() &&
          await _inside(file.path, directory)) {
        if (row['delete_local'] != true) {
          final base = await getApplicationSupportDirectory();
          final retained = Directory('${base.path}/downloads');
          await retained.create(recursive: true);
          final name = '${row['name'] ?? 'download'}'.replaceAll(
            RegExp(r'[/\\:\x00-\x1f]'),
            '_',
          );
          final destination = File('${retained.path}/${row['id']}-$name');
          // Persist the destination before rename. Re-entry after process death
          // sees the same destination and cannot delete the only finished copy.
          row['retained_download_path'] = destination.path;
          store.put(row);
          if (await destination.exists()) {
            final originalHash = await sha256.bind(file.openRead()).first;
            final retainedHash = await sha256
                .bind(destination.openRead())
                .first;
            if (originalHash != retainedHash)
              throw const CleanupBlocked('local_conflict');
          } else {
            await file.rename(destination.path);
          }
        }
      } else if (await file.exists() && row['delete_local'] == true) {
        final base = await getApplicationSupportDirectory();
        final retained = Directory('${base.path}/downloads');
        if (await retained.exists() && await _inside(file.path, retained))
          await file.delete();
      }
    }
    // local_path may refer to the user's source. Only delete task-owned caches.
    if (await directory.exists()) await directory.delete(recursive: true);
    for (final child in row['file_children'] as List? ?? []) {
      if (!_cleanupId(child) || store.get('$child') != null) continue;
      final orphan = await cleanupDirectory('$child');
      if (await FileSystemEntity.type(orphan.path, followLinks: false) ==
          FileSystemEntityType.link)
        continue;
      if (await orphan.exists()) await orphan.delete(recursive: true);
    }
  }

  /// Persist stop intent before cancelling. Wait for all stale callbacks before
  /// constructing the manifest, then atomically publish GC work and remove history.
  Future<void> deleteTask(Map<String, dynamic> requested) {
    final id = '${requested['id']}';
    final previous = deletingTasks[id];
    if (previous != null) return previous;
    final operation = _deleteTask(requested);
    deletingTasks[id] = operation;
    return operation.whenComplete(() => deletingTasks.remove(id));
  }

  Future<void> _deleteTask(Map<String, dynamic> requested) async {
    final id = '${requested['id']}';
    var row = store.get(id) ?? Map<String, dynamic>.from(requested);
    row['status_before_delete'] ??= row['status'];
    row['status'] = 'deleting';
    row['history_hidden'] = true;
    row['delete_local'] = requested['delete_local'] == true;
    store.put(row);
    running[id]?.cancel();
    while (running.containsKey(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    row = store.get(id) ?? row;
    for (final child in store.all().where(
      (c) => c['archive_parent'] == id || c['file_parent'] == id,
    )) {
      child['delete_local'] = false;
      await deleteTask(child);
    }
    final job = cleanupManifest(row);
    // A previously staged manifest survives a crash between rename and DELETE.
    if (!store.cleanupJobs().any((j) => j['id'] == id)) store.putCleanup(job);
    await _cleanLocal(row);
    store.transaction(() {
      final saved = store.cleanupJobs().firstWhere((j) => j['id'] == id);
      if ((saved['steps'] as List).isEmpty) {
        store.deleteCleanup(id);
      } else {
        saved['ready'] = true;
        store.putCleanup(saved);
      }
      store.delete(id);
    });
  }

  /// Cancellation keeps its history but schedules the same safe garbage manifest.
  Future<void> cleanup(Map<String, dynamic> oldRow) async {
    final id = '${oldRow['id']}';
    while (running.containsKey(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final row = store.get(id);
    if (row == null ||
        row['status'] == 'deleting' ||
        row['cleanup_enqueued'] == true)
      return;
    final job = cleanupManifest(row)..['ready'] = true;
    store.transaction(() {
      if ((job['steps'] as List).isNotEmpty) store.putCleanup(job);
      row['cleanup_enqueued'] = true;
      row.remove('cleanup_pending');
      store.put(row);
    });
    // Cancel keeps local checkpoints until explicit removal. In particular a
    // completed download in its task directory must remain available to users.
  }

  Future<void> migrateCleanup() async {
    for (final row in store.all()) {
      if (running.containsKey(row['id']) ||
          deletingTasks.containsKey(row['id']))
        continue;
      try {
        if (row['status'] == 'deleting' || row['history_hidden'] == true) {
          await deleteTask(row);
        } else if (row['cleanup_pending'] == true) {
          await cleanup(row);
        }
      } catch (_) {
        final current = store.get('${row['id']}');
        if (current != null) {
          // A failed local removal stays visible and recoverable, not silently
          // hidden behind a generic network retry message.
          current['history_hidden'] = false;
          current['status'] = 'failed';
          current['cleanup_local_failed'] = true;
          current['error'] = '本机清理未完成，请检查存储空间或文件权限后重试';
          store.put(current);
        }
      }
    }
  }

  void guardCleanup(Map<String, dynamic> job, Map<String, dynamic> step) {
    if (!visible || closed || switching)
      throw const CleanupBlocked('execution');
    if (maintenanceDeadline?.isBefore(DateTime.now()) == true)
      throw TimeoutException('Cleanup deadline');
    if (step['kind'] == 'native_journal' ||
        step['kind'] == 'file_temp' &&
            (step['location'] as Map)['local'] == true)
      return;
    if (!connected || !wifi && job['cellular'] != true)
      throw const CleanupBlocked('execution');
    if (step['kind'] == 'file_temp') return;
    final scope = job['scope'] as Map;
    if ('${scope['cloud_account'] ?? ''}'.isEmpty ||
        scope['cloud_account'] != cloudAccount ||
        scope['server'] != canonicalTaskServer(api.root))
      throw const CleanupBlocked('account');
    if (!_cleanupId(scope['system_device_id']) ||
        scope['system_device_id'] != api.session['device_id'])
      throw const CleanupBlocked('legacy_identity');
    for (final key in ['binding_id', 'source_id', 'cloud_root_id']) {
      if (!_cleanupId(scope[key]) || scope[key] != config[key])
        throw const CleanupBlocked('ownership');
    }
  }

  Future<void> guardFileCleanup(
    Map<String, dynamic> job,
    Map<String, dynamic> step,
  ) async {
    guardCleanup(job, step);
    final location = step['location'] as Map;
    if (location['connection_id'] != null && cleanupProvider == null) {
      final connections = await FileConnection.all();
      final match = connections
          .where((c) => c.id == location['connection_id'])
          .firstOrNull;
      if (match == null || match.identity != location['connection_identity'])
        throw const CleanupBlocked('connection');
    }
    guardCleanup(job, step);
  }

  /// Overrideable boundary makes fake providers test the real checkpoint loop.
  Future<void> executeCleanupStep(
    Map<String, dynamic> job,
    Map<String, dynamic> step,
  ) async {
    final scope = Map<String, dynamic>.from(job['scope'] as Map);
    final kind = step['kind'];
    if (kind == 'blocked') throw CleanupBlocked('${step['code']}');
    guardCleanup(job, step);
    if (kind == 'native_journal') {
      try {
        await const MethodChannel(
          'imagefind/saf',
        ).invokeMethod<void>('forgetFileOperation', {'key': step['key']});
      } on MissingPluginException {
        /* Old host has no journal. */
      }
      return;
    }
    if (kind == 'file_temp') {
      final location = Map<String, dynamic>.from(step['location'] as Map);
      final provider = await (cleanupProvider ?? providerForLocation)(location);
      try {
        cancelMaintenance = provider.close;
        await guardFileCleanup(job, step);
        final item = await provider.stat('${step['path']}');
        if (item == null) return;
        if (item['name'] != step['name'] ||
            step['sha256'] == null ||
            item['size'] != step['size'])
          throw const CleanupBlocked('object_changed');
        final digest = await sha256
            .bind(
              provider
                  .read('${step['path']}')
                  .timeout(const Duration(seconds: 15)),
            )
            .first;
        if ('$digest' != step['sha256'])
          throw const CleanupBlocked('object_changed');
        await guardFileCleanup(job, step);
        await provider.delete('${step['path']}', false);
      } finally {
        provider.close();
        cancelMaintenance = null;
      }
      return;
    }
    final account = '${scope['cloud_account'] ?? ''}';
    if (account.isEmpty ||
        account != cloudAccount ||
        '${scope['server']}'.isEmpty ||
        scope['server'] != canonicalTaskServer(api.root))
      throw const CleanupBlocked('account');
    if (!_cleanupId(scope['system_device_id']) ||
        scope['system_device_id'] != api.session['device_id']) {
      throw const CleanupBlocked('legacy_identity');
    }
    if (kind == 'cloud_temp') {
      if (!_cleanupId(scope['cloud_root_id']))
        throw const CleanupBlocked('ownership');
      final provider = await cloud({'cloud_account': account});
      try {
        cancelMaintenance = provider.close;
        provider.control.options.connectTimeout = const Duration(seconds: 10);
        provider.control.options.receiveTimeout = const Duration(seconds: 15);
        guardCleanup(job, step);
        final staging = await provider.child(
          '${scope['cloud_root_id']}',
          '.imagefind-upload-${job['id']}',
        );
        if (staging == null) return;
        final item = await provider.child(
          '${staging['fileId']}',
          '${step['name']}',
        );
        if (item == null)
          return; // Already trashed or promoted; never follow its ID to the final location.
        if (item['fileId'] != step['file_id'])
          throw const CleanupBlocked('object_changed');
        guardCleanup(job, step);
        await provider.trash('${step['file_id']}');
      } finally {
        provider.close();
        cancelMaintenance = null;
      }
      return;
    }
    if (!_cleanupId(scope['system_device_id']))
      throw const CleanupBlocked('legacy_identity');
    final scoped = _CleanupApi(
      '${scope['server']}',
      '${scope['system_device_id']}',
      () => guardCleanup(job, step),
    );
    scoped.dio.options.connectTimeout = const Duration(seconds: 10);
    scoped.dio.options.receiveTimeout = const Duration(seconds: 15);
    cancelMaintenance = () => scoped.dio.close(force: true);
    try {
      final endpoint = 'direct-transfers/${step['registration_id']}';
      if (kind == 'complete') {
        guardCleanup(job, step);
        await scoped.map(
          '$endpoint/complete',
          method: 'POST',
          data: {
            'cloud_file_id': step['file_id'],
            'ciphertext_sha256': step['sha256'],
          },
        );
      } else if (kind == 'reservation') {
        final current = await scoped.map(endpoint);
        if (current['status'] == 'registered' ||
            current['status'] == 'cancelled')
          return;
        if (current['status'] != 'reserved')
          throw const CleanupBlocked('remote_state');
        guardCleanup(job, step);
        await scoped.request(endpoint, method: 'DELETE');
      }
    } on DioException catch (error) {
      if (error.response?.statusCode != 404) rethrow;
    } finally {
      scoped.dio.close(force: true);
      cancelMaintenance = null;
    }
  }

  Future<void> processCleanup() async {
    if (!visible || closed || switching || maintenanceActive) return;
    for (final job in store.cleanupJobs()) {
      if (job['ready'] != true ||
          job['blocked'] == true ||
          (job['retry_at'] as int? ?? 0) >
              DateTime.now().millisecondsSinceEpoch)
        continue;
      final steps = job['steps'] as List;
      var next = (job['next'] as int? ?? 0);
      if (next >= steps.length) {
        store.deleteCleanup('${job['id']}');
        continue;
      }
      final step = Map<String, dynamic>.from(steps[next] as Map);
      final network =
          step['kind'] != 'native_journal' &&
          !(step['kind'] == 'file_temp' &&
              (step['location'] as Map)['local'] == true);
      if (network && (!connected || !wifi && job['cellular'] != true)) continue;
      try {
        maintenanceActive = true;
        maintenanceDeadline = DateTime.now().add(const Duration(seconds: 30));
        await publish();
        if (!visible || closed || switching)
          throw const CleanupBlocked('execution');
        // Close the actual resource on deadline. Future.timeout alone would
        // leave a destructive operation running after the journal advanced.
        final deadline = Timer(
          const Duration(seconds: 30),
          () => cancelMaintenance?.call(),
        );
        try {
          await (cleanupExecutor ?? executeCleanupStep)(job, step);
        } finally {
          deadline.cancel();
        }
        next++;
        job['next'] = next;
        job['attempts'] = 0;
        job.remove('error_code');
        job.remove('retry_at');
        if (next == steps.length)
          store.deleteCleanup('${job['id']}');
        else
          store.putCleanup(job);
      } catch (error) {
        final code = error is CleanupBlocked
            ? error.code
            : error is DioException
            ? switch (error.response?.statusCode) {
                401 => 'login',
                403 => 'permission',
                409 => 'remote_state',
                _ => 'network',
              }
            : error is PlatformException
            ? 'local_permission'
            : 'provider';
        // Never persist provider messages: they can contain credentials/URLs.
        final attempts = (job['attempts'] as int? ?? 0) + 1;
        job['attempts'] = attempts;
        job['error_code'] = code;
        if ({
          'permission',
          'remote_state',
          'local_permission',
          'object_changed',
          'legacy_identity',
          'connection',
        }.contains(code))
          job['blocked'] = true;
        final seconds = min(3600, 15 * (1 << min(attempts, 8)));
        job['retry_at'] =
            DateTime.now().millisecondsSinceEpoch + seconds * 1000;
        store.putCleanup(job);
      } finally {
        maintenanceActive = false;
        maintenanceDeadline = null;
        cancelMaintenance = null;
        await publish();
      }
      // One checkpoint per tick keeps transfer coordination responsive.
      return;
    }
  }
}
