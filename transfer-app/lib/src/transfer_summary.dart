/// A round contains leaf files once, independent of list filters and expansion.
Map<String, dynamic> summarizeTransfers(
  List<Map<String, dynamic>> rows, {
  String? kind,
}) {
  final parentIds = rows
      .map((r) => r['file_parent'] ?? r['archive_parent'])
      .whereType<String>()
      .toSet();
  final leaves = rows
      .where(
        (r) =>
            !parentIds.contains(r['id']) &&
            r['status'] != 'cancelled' &&
            r['status'] != 'deleting' &&
            r['history_hidden'] != true &&
            (kind == null || r['kind'] == kind),
      )
      .toList();
  int size(Map r) => (r['size'] as num? ?? 0).toInt().clamp(0, 1 << 62);
  bool complete(Map r) =>
      {'completed', 'registered', 'deduplicated'}.contains(r['status']);
  final total = leaves.fold<int>(0, (n, r) => n + size(r));
  final done = leaves.fold<int>(
    0,
    (n, r) =>
        n +
        (complete(r)
            ? size(r)
            : (r['done'] as num? ?? 0).toInt().clamp(0, size(r))),
  );
  final pending = leaves.where((r) => !complete(r)).length;
  final unknown =
      leaves.any((r) => size(r) == 0 && !complete(r)) ||
      leaves.any((r) => r['kind'] == 'file' && r['file_children'] == null);
  return {
    'count': leaves.length,
    'completed': leaves.where(complete).length,
    'pending': pending,
    'failed': leaves.where((r) => r['status'] == 'failed').length,
    'statusCounts': <String, int>{
      for (final status in leaves.map((r) => '${r['status']}').toSet())
        status: leaves.where((r) => '${r['status']}' == status).length,
    },
    'totalBytes': total,
    'doneBytes': done,
    'bytesPerSecond': leaves.fold<double>(
      0,
      (n, r) =>
          n +
          (complete(r) || {'paused', 'failed'}.contains(r['status'])
              ? 0
              : (r['speed'] as num? ?? 0).toDouble()),
    ),
    'percent': total <= 0
        ? 0
        : (100 * done / total).round().clamp(0, pending > 0 ? 99 : 100),
    'indeterminate': unknown || total == 0,
  };
}
