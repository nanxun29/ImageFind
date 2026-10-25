import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models.dart';
import '../update_coalescing.dart';
import '../state.dart';

class StorageLocationsControls extends ConsumerStatefulWidget {
  const StorageLocationsControls({super.key});
  @override
  ConsumerState<StorageLocationsControls> createState() =>
      _StorageLocationsControlsState();
}

class _StorageLocationsControlsState
    extends ConsumerState<StorageLocationsControls> {
  final _target = TextEditingController();
  final _selected = <String>{};
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _hashes;
  String? _error;
  bool _busy = false;
  bool _loading = false;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _foreground = true;

  bool get _canPoll =>
      _foreground &&
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      (ModalRoute.of(context)?.isCurrent ?? true);
  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (_foreground && _canPoll) unawaited(_load());
      },
    );
    unawaited(_load());
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_canPoll) unawaited(_load());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle?.dispose();
    _target.dispose();
    super.dispose();
  }

  bool get _running => const {
    'waiting',
    'copying',
  }.contains(asJsonMap(_data?['migration'])['status']);
  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final api = ref.read(apiProvider);
      final data = await api.getMap('storage/locations');
      final migration = asJsonMap(data['migration']);
      final hashes = const {'waiting', 'copying'}.contains(migration['status'])
          ? _hashes
          : await api.getMap('storage/content-hashes');
      if (!mounted) return;
      if (_target.text.isEmpty) _target.text = '${data['target_root'] ?? ''}';
      if (_error == null &&
          sameSnapshot(data, _data) &&
          sameSnapshot(hashes, _hashes))
        return;
      setState(() {
        _error = null;
        _data = data;
        _hashes = hashes;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      _loading = false;
    }
  }

  Future<void> _perform(
    String path, [
    Map<String, dynamic> body = const {},
  ]) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(apiProvider).postMap(path, data: body);
      await _load();
      if (mounted) {
        final message = switch (path) {
          'storage/locations/migrate' => '迁移任务已提交',
          'storage/locations/cleanup' => '旧副本清理请求已提交',
          'storage/content-hashes/start' => '内容指纹补全任务已提交',
          'storage/content-hashes/resume' => '内容指纹补全已继续',
          'storage/content-hashes/pause' => '内容指纹补全已暂停',
          _ => '操作已完成',
        };
        showMessage(context, message);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final migration = asJsonMap(_data?['migration']);
    final categories = asJsonList(_data?['categories']);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('程序数据存储位置', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('填写服务器 / NAS 上的目录。仅迁移勾选分类，其他数据继续使用原位置。'),
        const SizedBox(height: 16),
        TextField(
          controller: _target,
          enabled: !_busy && !_running,
          decoration: const InputDecoration(
            labelText: '统一目标目录',
            hintText: '/vol2/ImageFindData',
          ),
        ),
        const SizedBox(height: 16),
        for (final category in categories)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text('${category['label']}'),
            subtitle: Text(
              '${category['path']}\n${((category['bytes'] as num? ?? 0) / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB · 磁盘可用 ${((category['available_bytes'] as num? ?? 0) / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB',
            ),
            value: _selected.contains(category['id']),
            onChanged: _busy || _running
                ? null
                : (checked) => setState(() {
                    if (checked == true) {
                      _selected.add('${category['id']}');
                    } else {
                      _selected.remove(category['id']);
                    }
                  }),
          ),
        const Text('AI 索引由 PostgreSQL 数据库服务管理，当前不支持在此迁移。'),
        const SizedBox(height: 16),
        FilledButton(
          onPressed:
              _busy ||
                  _running ||
                  _selected.isEmpty ||
                  (migration['status'] == 'completed' &&
                      migration['cleaned'] != true)
              ? null
              : () => _perform('storage/locations/migrate', {
                  'target': _target.text.trim(),
                  'categories': _selected.toList(),
                }),
          child: const Text('迁移所选数据'),
        ),
        if (_running) ...[
          const SizedBox(height: 12),
          Text(
            migration['status'] == 'waiting'
                ? '正在等待文件释放，新的文件操作已暂停'
                : '正在复制并校验文件',
          ),
          LinearProgressIndicator(
            value: (migration['progress'] as num? ?? 0).toDouble(),
          ),
        ],
        if (migration['status'] == 'failed') ...[
          Text('迁移失败：${migration['error']}'),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () => _perform('storage/locations/migrate', {
                    'target': migration['target'],
                    'categories': migration['categories'],
                    'retry': true,
                  }),
            child: const Text('重试迁移'),
          ),
        ],
        if (migration['status'] == 'completed') ...[
          Text(migration['cleaned'] == true ? '迁移完成，旧副本已清理' : '迁移完成，旧副本已保留'),
          if (migration['cleaned'] != true)
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => _perform('storage/locations/cleanup'),
              child: const Text('校验并清理旧副本'),
            ),
        ],
        const SizedBox(height: 24),
        Text('重复文件检查', style: Theme.of(context).textTheme.titleLarge),
        const Text('旧媒体需要先补全内容指纹，才能在同一个存储连接内秒传。补全会读取媒体文件，远程文件使用缓存。'),
        Text(
          '已核验 ${_hashes?['verified'] ?? 0} / ${_hashes?['total'] ?? 0} 个文件',
        ),
        if (asJsonMap(_hashes?['job'])['error'] != null)
          Text('${asJsonMap(_hashes?['job'])['error']}'),
        OutlinedButton(
          onPressed: _busy || _running
              ? null
              : () => _perform(
                  'storage/content-hashes/${_hashes?['paused'] == true ? 'resume' : 'start'}',
                ),
          child: Text(_hashes?['paused'] == true ? '继续补全' : '补全旧媒体内容指纹'),
        ),
        TextButton(
          onPressed: _busy || _running || _hashes?['paused'] == true
              ? null
              : () => _perform('storage/content-hashes/pause'),
          child: const Text('暂停补全'),
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (_data == null)
          TextButton(onPressed: _load, child: const Text('重新载入存储设置')),
      ],
    );
  }
}
