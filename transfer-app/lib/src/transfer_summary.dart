/// A round contains leaf files once, independent of list filters and expansion.
class TransferSummaryIndex {
  final _rows = <String, Map<String, dynamic>>{};
  final _parents = <String, int>{};
  final _leaves = <String, Map<String, dynamic>>{};
  final _buckets = <String, _SummaryBucket>{'all': _SummaryBucket()};

  void update(String id, Map<String, dynamic>? row) {
    final old = _rows[id];
    String? parent(Map<String, dynamic>? r) =>
        (r?['file_parent'] ?? r?['archive_parent']) as String?;
    final affected = {id, ?parent(old), ?parent(row)};
    for (final key in affected) {
      final leaf = _leaves.remove(key);
      if (leaf != null) _adjust(leaf, -1);
    }
    final previous = parent(old);
    if (previous != null) _parents.update(previous, (n) => n - 1);
    if (row == null) {
      _rows.remove(id);
    } else {
      _rows[id] = row;
    }
    final next = parent(row);
    if (next != null) _parents.update(next, (n) => n + 1, ifAbsent: () => 1);
    for (final key in affected) {
      final value = _rows[key];
      if (value == null ||
          (_parents[key] ?? 0) > 0 ||
          value['history_hidden'] == true ||
          {'cancelled', 'deleting'}.contains(value['status']))
        continue;
      _leaves[key] = value;
      _adjust(value, 1);
    }
  }

  void _adjust(Map<String, dynamic> row, int direction) {
    _buckets['all']!.adjust(row, direction);
    (_buckets['${row['kind']}'] ??= _SummaryBucket()).adjust(row, direction);
  }

  Map<String, dynamic> summary([String? kind]) =>
      (_buckets[kind ?? 'all'] ?? _SummaryBucket()).value;
}

class _SummaryBucket {
  int count = 0, completed = 0, failed = 0, total = 0, done = 0, unknown = 0;
  double speed = 0;
  final statuses = <String, int>{};
  void adjust(Map<String, dynamic> row, int direction) {
    final size = (row['size'] as num? ?? 0).toInt().clamp(0, 1 << 62);
    final complete = {
      'completed',
      'registered',
      'deduplicated',
    }.contains(row['status']);
    final status = '${row['status']}';
    count += direction;
    completed += complete ? direction : 0;
    failed += status == 'failed' ? direction : 0;
    total += direction * size;
    done +=
        direction *
        (complete ? size : (row['done'] as num? ?? 0).toInt().clamp(0, size));
    unknown +=
        (size == 0 && !complete ||
            row['kind'] == 'file' && row['file_children'] == null)
        ? direction
        : 0;
    speed +=
        direction *
        (complete || {'paused', 'failed'}.contains(status)
            ? 0
            : (row['speed'] as num? ?? 0).toDouble());
    statuses.update(status, (n) => n + direction, ifAbsent: () => direction);
    if (statuses[status] == 0) statuses.remove(status);
  }

  Map<String, dynamic> get value => {
    'count': count,
    'completed': completed,
    'pending': count - completed,
    'failed': failed,
    'statusCounts': Map<String, int>.from(statuses),
    'totalBytes': total,
    'doneBytes': done,
    'bytesPerSecond': speed.abs() < 0.0001 ? 0.0 : speed,
    'percent': total <= 0
        ? 0
        : (100 * done / total).round().clamp(0, count > completed ? 99 : 100),
    'indeterminate': unknown > 0 || total == 0,
  };
}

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
