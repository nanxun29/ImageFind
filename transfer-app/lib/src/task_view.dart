/// Deliberately excludes checkpoints, credentials and directory manifests.
/// Only this projection may cross the worker/UI progress channel.
Map<String, dynamic> taskView(Map<String, dynamic> row) {
  const fields = {
    'id',
    'kind',
    'name',
    'status',
    'size',
    'done',
    'speed',
    'speed_sample_at',
    'server',
    'cloud_account',
    'source_id',
    'cloud_root_id',
    'binding_id',
    'retry_at',
    'round_id',
    'history_hidden',
    'file_parent',
    'archive_parent',
    'file_group_completed',
    'file_import_incremental',
    'file_import_ready',
    'file_import_manifest_ready',
    'archive_group_completed',
    'failed_children',
    'registration_id',
    'receipt_needs_verification',
    'video_id',
    'organization_status',
    'organization_error',
    'media_status',
    'cellular',
    'promoted',
    'cleanup_local_failed',
    'cleanup_pending',
    'cleanup_enqueued',
    'resume_pending',
    'resume_block_code',
    'resume_block_reason',
    'failure_stage',
    'error',
    'preparation_progress',
    'result_message',
    'destination_label',
    'collection_id',
    'collection_parent_id',
    'existing_path',
    'archive_id',
    'target_uri',
    'download_path',
    'target_local',
    'file_action',
  };
  final view = <String, dynamic>{
    for (final field in fields)
      if (row.containsKey(field)) field: row[field],
  };
  for (final field in ['file_source', 'file_target']) {
    final value = row[field];
    if (value is Map) {
      view[field] = {
        for (final key in ['local', 'connection_id'])
          if (value.containsKey(key)) key: value[key],
      };
    }
  }
  if (row['file_import_source'] is Map) {
    view['file_import_source'] = {
      'local': (row['file_import_source'] as Map)['local'],
    };
  }
  if (row['file_import_entries'] != null) view['has_import_manifest'] = true;
  if (row['file_children'] is List) view['file_children'] = const [];
  if (row['operation_result'] is Map) {
    final result = row['operation_result'] as Map;
    view['operation_counts'] = {
      for (final key in ['completed', 'skipped'])
        key: (result[key] as List?)?.length ?? 0,
    };
  }
  return view;
}

bool matchesTaskFilter(Map<String, dynamic> task, String filter) {
  final done = const {
    'completed',
    'registered',
    'deduplicated',
    'cancelled',
  }.contains(task['status']);
  final attention =
      const {
        'failed',
        'partial_failed',
        'paused',
        'login_required',
        'waiting_wifi',
        'offline',
      }.contains(task['status']) ||
      task['organization_error'] != null;
  return switch (filter) {
    'done' => done && !attention,
    'attention' => attention,
    'active' => !done && !attention,
    _ => true,
  };
}
