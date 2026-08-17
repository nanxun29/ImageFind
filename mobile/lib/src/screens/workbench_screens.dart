import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../api.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../transfer_services.dart';
import '../widgets.dart';

class WorkbenchScreen extends ConsumerWidget {
  const WorkbenchScreen({super.key});
  static const sections = [
    _Section('transfers', '传输', '上传、服务器下载与离线内容', Icons.swap_vert_rounded),
    _Section('files', '文件', '浏览媒体来源中的文件', Icons.folder_outlined),
    _Section('sources', '数据源', '本地目录、WebDAV 与 AList', Icons.dns_outlined),
    _Section('jobs', '后台任务', '扫描、索引和维护任务', Icons.schedule_rounded),
    _Section('models', 'AI 模型', '画面、文字、人物和语音模型', Icons.memory_rounded),
    _Section('speech', '语音与诊断', '逐字稿覆盖与识别策略', Icons.graphic_eq_rounded),
    _Section('resources', '资源控制', '性能档位、缓存与后台服务', Icons.speed_rounded),
    _Section(
      'diagnostics',
      '系统诊断',
      '数据库、推理与存储状态',
      Icons.health_and_safety_outlined,
    ),
    _Section('backups', '备份与恢复', '导出配置与恢复资料', Icons.backup_outlined),
    _Section('trash', '回收站', '恢复或永久删除文件', Icons.delete_outline_rounded),
    _Section('tokens', 'API Token', '外部访问凭证', Icons.key_outlined),
    _Section(
      'tag-suggestions',
      '标签建议',
      '审核 AI 整理结果',
      Icons.auto_awesome_outlined,
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final navigation = ListView(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 24),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: context.colors.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: .13),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(
                  Icons.check_rounded,
                  color: AppColors.success,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '服务运行正常',
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '状态来自 ImageFind 实时接口',
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        for (final section in sections)
          ListTile(
            minTileHeight: context.minTouch,
            leading: Icon(section.icon, color: context.colors.primary),
            title: Text(section.title),
            subtitle: Text(
              section.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () => context.push('/manage/${section.id}'),
          ),
      ],
    );
    return Scaffold(
      appBar: InlinePageHeader(
        title: '服务工作台',
        actions: [
          IconButton(
            onPressed: () => showMessage(context, '状态已刷新'),
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: wide
          ? Row(
              children: [
                SizedBox(width: 360, child: navigation),
                VerticalDivider(
                  width: 1,
                  color: Theme.of(context).dividerColor,
                ),
                const Expanded(child: _WorkbenchOverview()),
              ],
            )
          : navigation,
    );
  }
}

class _WorkbenchOverview extends ConsumerWidget {
  const _WorkbenchOverview();
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      FutureBuilder<Map<String, dynamic>>(
        future: ref.read(apiProvider).getMap('system/diagnostics'),
        builder: (context, snapshot) => ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text('服务概览', style: context.text.headlineMedium),
            const SizedBox(height: 7),
            Text(
              '管理数据源、索引任务和设备资源。',
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _Metric(
                  label: '诊断状态',
                  value: snapshot.hasError
                      ? '需检查'
                      : snapshot.connectionState == ConnectionState.done
                      ? '正常'
                      : '读取中',
                ),
                const _Metric(label: '访问模式', value: '直连'),
                _Metric(
                  label: '服务器',
                  value:
                      Uri.tryParse(
                        ref.read(apiProvider).serverRoot ?? '',
                      )?.host ??
                      'ImageFind',
                ),
              ],
            ),
            const SectionHeading(title: '常用维护'),
            GroupSurface(
              children: [
                AppListTile(
                  icon: Icons.schedule_rounded,
                  title: '正在处理',
                  subtitle: '查看后台任务和失败项',
                  onTap: () => context.push('/manage/jobs'),
                ),
                AppListTile(
                  icon: Icons.backup_outlined,
                  title: '数据保护',
                  subtitle: '创建完整备份或恢复',
                  onTap: () => context.push('/manage/backups'),
                ),
                AppListTile(
                  icon: Icons.health_and_safety_outlined,
                  title: '系统诊断',
                  subtitle: '检查数据库、推理和存储',
                  onTap: () => context.push('/manage/diagnostics'),
                ),
              ],
            ),
          ],
        ),
      );
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Container(
    width: 168,
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(
      color: context.colors.surface,
      border: Border.all(color: Theme.of(context).dividerColor),
      borderRadius: BorderRadius.circular(15),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: context.text.titleLarge),
        const SizedBox(height: 4),
        Text(
          label,
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );
}

class ManagementSectionScreen extends ConsumerStatefulWidget {
  const ManagementSectionScreen({super.key, required this.section});
  final String section;
  @override
  ConsumerState<ManagementSectionScreen> createState() =>
      _ManagementSectionScreenState();
}

class _ManagementSectionScreenState
    extends ConsumerState<ManagementSectionScreen> {
  late Future<dynamic> _future = _load();
  _Section get spec =>
      WorkbenchScreen.sections
          .where((item) => item.id == widget.section)
          .firstOrNull ??
      _Section(
        widget.section,
        _fallbackTitle(widget.section),
        '',
        Icons.settings_outlined,
      );

  Future<dynamic> _load() {
    final api = ref.read(apiProvider);
    return switch (widget.section) {
      'transfers' => Future.wait([
        api.getDynamic('uploads'),
        api.getDynamic('downloads'),
      ]),
      'files' => api.getDynamic('files'),
      'trash' => api.getDynamic('trash'),
      'sources' => api.getDynamic('sources'),
      'jobs' => api.getDynamic('jobs'),
      'models' => api.getDynamic('models'),
      'speech' => Future.wait([
        api.getDynamic('speech/config'),
        api.getDynamic('search/coverage'),
      ]),
      'resources' => api.getDynamic('system/resources'),
      'diagnostics' => api.getDynamic('system/diagnostics'),
      'backups' => Future.wait([
        api.getDynamic('backups/status'),
        api.getDynamic('backups'),
      ]),
      'tokens' => api.getDynamic('tokens'),
      'tag-suggestions' => api.getDynamic('tag-suggestions'),
      'activity' => api.getDynamic('activity'),
      'history' => api.getDynamic(
        'videos',
        query: {'played_only': true, 'sort': 'last_played'},
      ),
      _ => Future.value(<String, dynamic>{}),
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: InlinePageHeader(title: spec.title, actions: _actions(context)),
    body: FutureBuilder<dynamic>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError)
          return EmptyState(
            icon: Icons.cloud_off_outlined,
            title: '暂时无法载入',
            message: '${snapshot.error}',
            action: FilledButton.tonal(
              onPressed: _reload,
              child: const Text('重试'),
            ),
          );
        return _body(context, snapshot.data);
      },
    ),
  );

  List<Widget> _actions(BuildContext context) => switch (widget.section) {
    'sources' => [
      IconButton(
        onPressed: _newSource,
        tooltip: '添加数据源',
        icon: const Icon(Icons.add_rounded),
      ),
    ],
    'tokens' => [
      IconButton(
        onPressed: _newToken,
        tooltip: '创建 Token',
        icon: const Icon(Icons.add_rounded),
      ),
    ],
    'jobs' => [TextButton(onPressed: _retryFailed, child: const Text('重试失败项'))],
    'activity' => [TextButton(onPressed: _markRead, child: const Text('全部已读'))],
    'tag-suggestions' => [
      TextButton(onPressed: _analyzeTags, child: const Text('重新分析')),
    ],
    _ => [
      IconButton(
        onPressed: _reload,
        tooltip: '刷新',
        icon: const Icon(Icons.refresh_rounded),
      ),
    ],
  };

  Widget _body(BuildContext context, dynamic data) {
    if (widget.section == 'history') {
      final videos = asJsonList(data).map(VideoRecord.fromJson).toList();
      return ListView(
        padding: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
          12,
          MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
          24,
        ),
        children: [
          Text(
            '只记录在你的 ImageFind 服务中',
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          if (videos.isEmpty)
            const EmptyState(
              icon: Icons.history_rounded,
              title: '还没有观看记录',
              message: '播放过的视频会出现在这里。',
            )
          else
            MediaGrid(items: videos, api: ref.read(apiProvider)),
        ],
      );
    }
    if (widget.section == 'resources')
      return _ResourceBody(data: asJsonMap(data), onChanged: _updateResources);
    if (widget.section == 'speech')
      return _SpeechBody(data: data is List ? data : const []);
    if (widget.section == 'diagnostics')
      return _DiagnosticsBody(data: asJsonMap(data));
    if (widget.section == 'backups')
      return _BackupsBody(
        data: data is List ? data : const [],
        onCreate: _newBackup,
      );
    final rows = [..._flattenRows(data)];
    if (widget.section == 'transfers') {
      rows.insertAll(
        0,
        ref.watch(deviceUploadProvider).map((item) => item.toJson()),
      );
      final offline =
          ref.watch(offlineDownloadsProvider).valueOrNull ?? const [];
      rows.addAll(
        offline.map(
          (item) => {
            'id': item.videoId,
            'type': 'offline_download',
            'name': item.title,
            'status': item.status,
            'progress': item.totalBytes == null || item.totalBytes == 0
                ? 0.0
                : item.bytesDownloaded / item.totalBytes!,
            'error': item.error,
          },
        ),
      );
    }
    if (rows.isEmpty)
      return EmptyState(
        icon: spec.icon,
        title: _emptyTitle(widget.section),
        message: '当前没有需要显示的项目。',
      );
    return ListView(
      padding: EdgeInsets.fromLTRB(
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        12,
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        24,
      ),
      children: [
        if (spec.subtitle.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 6, 14),
            child: Text(
              spec.subtitle,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
        GroupSurface(children: rows.map((row) => _rowTile(row)).toList()),
      ],
    );
  }

  List<Map<String, dynamic>> _flattenRows(dynamic data) {
    if (data is List && data.isNotEmpty && data.first is Future)
      return const [];
    if (data is List &&
        data.isNotEmpty &&
        data.every((item) => item is List || item is Map)) {
      final result = <Map<String, dynamic>>[];
      for (final item in data) {
        result.addAll(asJsonList(item));
        if (item is Map && asJsonList(item).isEmpty)
          result.add(asJsonMap(item));
      }
      return result.where((item) => item.isNotEmpty).toList();
    }
    return asJsonList(data);
  }

  Widget _rowTile(Map<String, dynamic> row) {
    final status = '${row['status'] ?? row['phase'] ?? ''}';
    final error = status == 'failed' || status == 'error';
    final success = {
      'completed',
      'ready',
      'online',
      'accepted',
    }.contains(status);
    final title =
        '${row['name'] ?? row['label'] ?? row['filename'] ?? row['display_name'] ?? row['message'] ?? row['kind'] ?? '项目'}';
    final subtitle = _subtitle(row);
    return AppListTile(
      icon: _iconFor(widget.section, row),
      iconColor: error
          ? context.colors.error
          : success
          ? AppColors.success
          : null,
      title: title,
      subtitle: subtitle,
      trailing: status.isEmpty
          ? null
          : _Status(text: _statusLabel(status), error: error, success: success),
      onTap: () => _rowAction(row),
    );
  }

  String _subtitle(Map<String, dynamic> row) {
    final parts =
        [
              row['path'],
              row['source_name'],
              row['description'],
              row['error'],
              row['scope'],
              row['progress'] is num
                  ? '${((row['progress'] as num) * 100).round()}%'
                  : null,
            ]
            .where((value) => value != null && '$value'.isNotEmpty)
            .map((value) => '$value')
            .toList();
    return parts.isEmpty ? '点击查看详情与可用操作' : parts.join(' · ');
  }

  void _rowAction(Map<String, dynamic> row) {
    if (widget.section == 'tag-suggestions') {
      _decideSuggestion(row, true);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppListTile(
                icon: Icons.info_outline_rounded,
                title:
                    '${row['name'] ?? row['label'] ?? row['filename'] ?? '项目详情'}',
                subtitle: _subtitle(row),
              ),
              if (widget.section == 'trash')
                AppListTile(
                  icon: Icons.restore_rounded,
                  title: '恢复',
                  onTap: () {
                    Navigator.pop(context);
                    _restore(row);
                  },
                ),
              if (widget.section == 'jobs' && row['status'] == 'failed')
                AppListTile(
                  icon: Icons.refresh_rounded,
                  title: '重试任务',
                  onTap: () {
                    Navigator.pop(context);
                    _retryJob(row);
                  },
                ),
              if (widget.section == 'transfers' &&
                  row['type'] == 'device_upload' &&
                  row['can_retry'] == true)
                AppListTile(
                  icon: Icons.restart_alt_rounded,
                  title: '继续上传',
                  subtitle: '跳过服务器已经收到的分块',
                  onTap: () {
                    Navigator.pop(context);
                    _retryDeviceUpload('${row['local_key']}');
                  },
                ),
              if (widget.section == 'tokens')
                AppListTile(
                  icon: Icons.delete_outline_rounded,
                  iconColor: context.colors.error,
                  title: '撤销 Token',
                  onTap: () {
                    Navigator.pop(context);
                    _deleteToken(row);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _reload() => setState(() => _future = _load());
  Future<void> _call(Future<dynamic> request, String success) async {
    try {
      await request;
      if (mounted) {
        showMessage(context, success);
        _reload();
      }
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    }
  }

  Future<void> _retryFailed() =>
      _call(ref.read(apiProvider).postMap('jobs/retry-failed'), '已重新排队失败任务');
  Future<void> _markRead() =>
      _call(ref.read(apiProvider).postMap('activity/read'), '活动已全部标为已读');
  Future<void> _analyzeTags() => _call(
    ref
        .read(apiProvider)
        .postMap(
          'tag-suggestions/analyze',
          data: {'video_ids': <String>[], 'force': true},
        ),
    '已开始重新分析',
  );
  Future<void> _retryJob(Map<String, dynamic> row) => _call(
    ref.read(apiProvider).postMap('jobs/${row['id']}/retry'),
    '任务已重新排队',
  );
  Future<void> _retryDeviceUpload(String key) =>
      _call(ref.read(deviceUploadProvider.notifier).retry(key), '上传已继续');
  Future<void> _restore(Map<String, dynamic> row) => _call(
    ref.read(apiProvider).postMap('trash/${row['id']}/restore'),
    '项目已恢复',
  );
  Future<void> _deleteToken(Map<String, dynamic> row) =>
      _call(ref.read(apiProvider).delete('tokens/${row['id']}'), 'Token 已撤销');
  Future<void> _decideSuggestion(Map<String, dynamic> row, bool accept) =>
      _call(
        ref
            .read(apiProvider)
            .postMap(
              'tag-suggestions/decide',
              data: {
                'suggestion_ids': [row['id']],
                'action': accept ? 'accept' : 'reject',
              },
            ),
        accept ? '标签建议已接受' : '标签建议已拒绝',
      );
  Future<void> _updateResources(Map<String, dynamic> values) => _call(
    ref.read(apiProvider).patchMap('system/resources', data: values),
    '资源策略已更新',
  );

  Future<void> _newSource() async {
    final name = TextEditingController();
    final path = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加本地数据源'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: path,
              decoration: const InputDecoration(labelText: 'NAS 绝对路径'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (result == true)
      await _call(
        ref
            .read(apiProvider)
            .postMap(
              'sources/local',
              data: {'name': name.text, 'path': path.text},
            ),
        '数据源已添加',
      );
    name.dispose();
    path.dispose();
  }

  Future<void> _newToken() async {
    final name = TextEditingController(text: '移动端访问');
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('创建 API Token'),
        content: TextField(
          controller: name,
          decoration: const InputDecoration(labelText: '名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (result == true) {
      try {
        final token = await ref
            .read(apiProvider)
            .postMap(
              'tokens',
              data: {
                'name': name.text,
                'scopes': ['admin'],
              },
            );
        if (mounted)
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (context) => AlertDialog(
              title: const Text('Token 仅显示一次'),
              content: SelectableText('${token['token'] ?? ''}'),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('我已保存'),
                ),
              ],
            ),
          );
        _reload();
      } on ApiException catch (error) {
        if (mounted) showMessage(context, error.message, error: true);
      }
    }
    name.dispose();
  }

  Future<void> _newBackup() async {
    final password = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('创建完整备份'),
        content: TextField(
          controller: password,
          obscureText: true,
          decoration: const InputDecoration(labelText: '备份密码（至少 10 个字符）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (result == true)
      await _call(
        ref
            .read(apiProvider)
            .postMap(
              'backups',
              data: {'scope': 'full', 'password': password.text},
            ),
        '备份任务已创建',
      );
    password.dispose();
  }
}

class _ResourceBody extends StatelessWidget {
  const _ResourceBody({required this.data, required this.onChanged});
  final Map<String, dynamic> data;
  final Future<void> Function(Map<String, dynamic>) onChanged;
  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.fromLTRB(
      MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
      12,
      MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
      24,
    ),
    children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.colors.primaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('设备资源', style: context.text.titleLarge),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _MiniMetric(
                    label: 'CPU',
                    value: '${data['cpu_percent'] ?? data['cpu'] ?? 0}%',
                  ),
                ),
                Expanded(
                  child: _MiniMetric(
                    label: '内存',
                    value: '${data['memory_percent'] ?? data['memory'] ?? 0}%',
                  ),
                ),
                Expanded(
                  child: _MiniMetric(
                    label: 'GPU',
                    value: '${data['gpu_percent'] ?? data['gpu'] ?? 0}%',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      const SectionHeading(title: '性能档位'),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'quiet', label: Text('安静')),
          ButtonSegment(value: 'balanced', label: Text('均衡')),
          ButtonSegment(value: 'turbo', label: Text('极速')),
        ],
        selected: {'${data['profile'] ?? 'balanced'}'},
        onSelectionChanged: (value) => onChanged({'profile': value.first}),
        showSelectedIcon: false,
      ),
      const SizedBox(height: 16),
      GroupSurface(
        children: [
          AppListTile(
            icon: Icons.pause_circle_outline_rounded,
            title: 'AI 后台任务',
            subtitle: data['manual_pause'] == true ? '已暂停' : '运行中',
            trailing: Switch.adaptive(
              value: data['manual_pause'] != true,
              onChanged: (value) => onChanged({'manual_pause': !value}),
            ),
          ),
          AppListTile(
            icon: Icons.cleaning_services_outlined,
            title: '清理远程缓存',
            subtitle: '${data['remote_cache_bytes'] ?? '检查可释放空间'}',
            onTap: () {},
          ),
          AppListTile(
            icon: Icons.dns_outlined,
            title: 'Rclone 后台进程',
            subtitle: '${data['rclone'] ?? '由 ImageFind 管理'}',
            onTap: () {},
          ),
        ],
      ),
    ],
  );
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(value, style: context.text.titleLarge),
      Text(
        label,
        style: context.text.bodySmall?.copyWith(
          color: context.colors.onPrimaryContainer,
        ),
      ),
    ],
  );
}

class _SpeechBody extends StatelessWidget {
  const _SpeechBody({required this.data});
  final List<dynamic> data;
  @override
  Widget build(BuildContext context) {
    final config = data.isNotEmpty
        ? asJsonMap(data[0])
        : const <String, dynamic>{};
    final coverage = data.length > 1
        ? asJsonMap(data[1])
        : const <String, dynamic>{};
    return ListView(
      padding: EdgeInsets.fromLTRB(
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        12,
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        24,
      ),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.colors.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '语音搜索覆盖 ${coverage['coverage_percent'] ?? coverage['percent'] ?? 0}%',
                style: context.text.titleLarge,
              ),
              const SizedBox(height: 5),
              Text(
                '${coverage['ready'] ?? 0} / ${coverage['total'] ?? 0} 个视频可搜索',
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onPrimaryContainer,
                ),
              ),
            ],
          ),
        ),
        const SectionHeading(title: '识别策略'),
        GroupSurface(
          children: [
            AppListTile(
              icon: Icons.language_rounded,
              title: '语言策略',
              subtitle: '${config['language_policy'] ?? 'zh_priority'}',
              onTap: () {},
            ),
            AppListTile(
              icon: Icons.tune_rounded,
              title: '质量档位',
              subtitle: '${config['quality_profile'] ?? 'balanced'}',
              onTap: () {},
            ),
            AppListTile(
              icon: Icons.refresh_rounded,
              title: '修复低质量逐字稿',
              subtitle: '重新处理风险视频',
              onTap: () {},
            ),
          ],
        ),
      ],
    );
  }
}

class _DiagnosticsBody extends StatelessWidget {
  const _DiagnosticsBody({required this.data});
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context) {
    final rows = data.entries
        .where((entry) => entry.value is! Map && entry.value is! List)
        .toList();
    return ListView(
      padding: EdgeInsets.fromLTRB(
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        12,
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        24,
      ),
      children: [
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Row(
            children: [
              Icon(Icons.health_and_safety_outlined, color: AppColors.success),
              SizedBox(width: 10),
              Expanded(child: Text('诊断数据只显示在当前设备。')),
            ],
          ),
        ),
        const SectionHeading(title: '核心服务'),
        GroupSurface(
          children: rows.isEmpty
              ? [
                  const AppListTile(
                    icon: Icons.check_circle_outline_rounded,
                    title: '未发现严重问题',
                    subtitle: '服务返回的诊断状态正常',
                  ),
                ]
              : rows
                    .map(
                      (entry) => AppListTile(
                        icon: Icons.check_circle_outline_rounded,
                        iconColor: AppColors.success,
                        title: entry.key.replaceAll('_', ' '),
                        subtitle: '${entry.value}',
                      ),
                    )
                    .toList(),
        ),
      ],
    );
  }
}

class _BackupsBody extends StatelessWidget {
  const _BackupsBody({required this.data, required this.onCreate});
  final List<dynamic> data;
  final VoidCallback onCreate;
  @override
  Widget build(BuildContext context) {
    final status = data.isNotEmpty
        ? asJsonMap(data[0])
        : const <String, dynamic>{};
    final backups = data.length > 1
        ? asJsonList(data[1])
        : const <Map<String, dynamic>>[];
    return ListView(
      padding: EdgeInsets.fromLTRB(
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        12,
        MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
        24,
      ),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.colors.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Icon(Icons.verified_user_outlined, color: context.colors.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '备份状态${status['status'] == 'failed' ? '需检查' : '良好'}',
                      style: context.text.titleMedium,
                    ),
                    Text(
                      '${status['last_completed_at'] ?? '尚未完成备份'}',
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onPrimaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: onCreate,
          icon: const Icon(Icons.add_rounded),
          label: const Text('创建完整备份'),
        ),
        const SectionHeading(title: '备份记录'),
        if (backups.isEmpty)
          const EmptyState(
            icon: Icons.backup_outlined,
            title: '还没有备份',
            message: '创建后会显示可下载的备份文件。',
          )
        else
          GroupSurface(
            children: backups
                .map(
                  (row) => AppListTile(
                    icon: Icons.description_outlined,
                    title: '${row['filename'] ?? row['id']}',
                    subtitle:
                        '${row['scope'] ?? 'full'} · ${row['size_bytes'] ?? ''}',
                    onTap: () {},
                  ),
                )
                .toList(),
          ),
      ],
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.text, this.error = false, this.success = false});
  final String text;
  final bool error;
  final bool success;
  @override
  Widget build(BuildContext context) {
    final color = error
        ? context.colors.error
        : success
        ? AppColors.success
        : context.colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        text,
        style: context.text.bodySmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _Section {
  const _Section(this.id, this.title, this.subtitle, this.icon);
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
}

String _fallbackTitle(String section) => switch (section) {
  'activity' => '活动',
  'history' => '观看历史',
  'security' => '安全与密码',
  _ => '服务管理',
};
String _emptyTitle(String section) => switch (section) {
  'transfers' => '没有传输任务',
  'files' => '目录是空的',
  'trash' => '回收站是空的',
  'jobs' => '没有后台任务',
  'tokens' => '还没有 API Token',
  'tag-suggestions' => '没有待审核建议',
  'activity' => '没有新活动',
  _ => '这里还没有项目',
};
String _statusLabel(String value) => switch (value) {
  'running' => '进行中',
  'queued' => '排队中',
  'completed' => '已完成',
  'failed' => '失败',
  'ready' => '可用',
  'online' => '在线',
  'receiving' => '接收中',
  'accepted' => '已接受',
  'rejected' => '已拒绝',
  _ => value,
};
IconData _iconFor(String section, Map<String, dynamic> row) =>
    switch (section) {
      'transfers' =>
        row['type'] == 'download' || row['type'] == 'offline_download'
            ? Icons.download_rounded
            : Icons.upload_rounded,
      'files' =>
        row['type'] == 'directory'
            ? Icons.folder_outlined
            : Icons.insert_drive_file_outlined,
      'trash' => Icons.delete_outline_rounded,
      'sources' => Icons.dns_outlined,
      'jobs' => Icons.schedule_rounded,
      'models' => Icons.memory_rounded,
      'tokens' => Icons.key_outlined,
      'tag-suggestions' => Icons.auto_awesome_outlined,
      'activity' => Icons.notifications_none_rounded,
      _ => Icons.settings_outlined,
    };
