int taskPriority(String status) => switch (status) {
  'uploading' => 0,
  'preparing' ||
  'hashing' ||
  'encrypting' ||
  'registering' ||
  'downloading' ||
  'copying' ||
  'exporting' ||
  'organizing' => 1,
  'queued' ||
  'waiting_duplicate' ||
  'waiting_system' ||
  'waiting_wifi' ||
  'offline' ||
  'login_required' ||
  'retrying' => 2,
  'paused' || 'failed' => 3,
  _ => 4,
};
List<Map<String, dynamic>> orderedTasks(List<Map<String, dynamic>> rows) {
  final indexed = rows.indexed.toList();
  indexed.sort((a, b) {
    final rank = taskPriority(
      '${a.$2['status']}',
    ).compareTo(taskPriority('${b.$2['status']}'));
    return rank == 0 ? a.$1.compareTo(b.$1) : rank;
  });
  return indexed.map((e) => e.$2).toList();
}
