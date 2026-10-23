/// Rolling network rate. A restarted attempt starts a fresh baseline.
class TransferRate {
  TransferRate({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final List<(DateTime, int)> _samples = [];
  void sample(int bytes) {
    final now = _clock();
    if (_samples.isNotEmpty && bytes < _samples.last.$2) _samples.clear();
    _samples.add((now, bytes));
    while (_samples.length > 2 &&
        now.difference(_samples[1].$1).inMilliseconds >= 8000) {
      _samples.removeAt(0);
    }
  }

  double? get bytesPerSecond {
    if (_samples.length < 2) return null;
    final now = _clock();
    final last = _samples.last;
    if (now.difference(last.$1).inMilliseconds >= 3000) return 0;
    final seconds = now.difference(_samples.first.$1).inMilliseconds / 1000;
    return seconds <= 0 ? null : (last.$2 - _samples.first.$2) / seconds;
  }
}

String formatTransferSize(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes < 0 ? 0.0 : bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final formatted = unit == 0
      ? value.round().toString()
      : value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return '$formatted ${units[unit]}';
}

String transferByteLabel(num done, num? total) =>
    '${formatTransferSize(done)} / ${total != null && total > 0 ? formatTransferSize(total) : '大小未知'}';

String transferRemaining(num done, num? total, num? speed) {
  if (!done.isFinite ||
      total == null ||
      !total.isFinite ||
      total <= done ||
      speed == null ||
      !speed.isFinite ||
      speed <= 0)
    return '';
  final seconds = ((total - (done < 0 ? 0 : done)) / speed).ceil();
  final minutes = (seconds / 60).ceil();
  final duration = seconds < 60
      ? '${(seconds / 5).ceil() * 5} 秒'
      : seconds < 3600
      ? '${(seconds / 60).ceil()} 分钟'
      : '${minutes ~/ 60} 小时${minutes % 60 == 0 ? '' : ' ${minutes % 60} 分钟'}';
  return '预计剩余 $duration';
}

String transferSpeedLabel(num? speed, [num? done, num? total]) {
  final label = speed == null ? '计算中' : '${formatTransferSize(speed)}/s';
  final remaining = done == null ? '' : transferRemaining(done, total, speed);
  return '$label${remaining.isEmpty ? '' : ' · $remaining'}';
}

/// Shared by the transfer center and Android notifications. Completed members
/// remain in the current batch so finishing one file cannot shrink its total.
Map<String, dynamic> summarizeTransfers(
  List<Map<String, dynamic>> rows, {
  Map<String, Map<String, dynamic>> live = const {},
}) {
  var total = 0, done = 0, pending = 0, failed = 0, unknown = false;
  var speed = 0.0;
  for (final stored in rows) {
    final row = {...stored, ...?live['${stored['task_key']}']};
    if (row['status'] == 'cancelled') continue;
    final size = (row['size'] as num?)?.toInt() ?? 0;
    final sent = (row['done'] as num?)?.toInt() ?? 0;
    final status = '${row['status']}';
    if (status == 'uploading' || status == 'downloading')
      speed += (row['bytesPerSecond'] as num?)?.toDouble() ?? 0;
    final complete = status == 'completed' || status == 'received';
    if (size <= 0 && !complete) unknown = true;
    total += size;
    done += complete ? size : sent.clamp(0, size);
    if (status == 'failed' || status == 'schedule_failed') {
      failed++;
    } else if (!complete) {
      pending++;
    }
  }
  return {
    'count': rows.where((row) => row['status'] != 'cancelled').length,
    'pending': pending,
    'failed': failed,
    'bytesPerSecond': speed,
    'totalBytes': total,
    'doneBytes': done,
    'indeterminate': unknown || total <= 0,
    'percent': total <= 0 ? 0 : (100 * done ~/ total).clamp(0, 100),
  };
}
