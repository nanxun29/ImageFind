import 'dart:convert';
import '../external_media.dart';
import '../media_readiness.dart';
import '../overlay_sheet.dart';
import 'dart:async';
import '../update_coalescing.dart';
import 'package:flutter/services.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../api.dart';
import 'backup_download.dart';
import 'storage_locations.dart';
import '../models.dart';
import '../offline_database.dart';
import '../offline_actions.dart';
import '../transfer_host.dart';
import '../transfer_policy.dart';
import '../state.dart';
import '../theme.dart';
import '../transfer_feed.dart';
import '../transfer_cover.dart';
import '../upload_cover_cache.dart';
import '../transfer_tile.dart';
import '../transfer_progress.dart';
import '../transfer_services.dart';
import '../upload_engine.dart';
import '../video_actions.dart';
import '../widgets.dart';

class WorkbenchScreen extends ConsumerWidget {
  const WorkbenchScreen({super.key});
  static const sections = [
    _Section('transfers', '传输', '本机上传、下载与离线内容', Icons.swap_vert_rounded),
    _Section(
      'server-transfers',
      '服务器传输',
      'NAS 离线下载与后台转存',
      Icons.cloud_sync_outlined,
    ),
    _Section('sources', '数据源', '本地目录、WebDAV 与 AList', Icons.dns_outlined),
    _Section('jobs', '后台任务', '扫描、索引和维护任务', Icons.schedule_rounded),
    _Section('models', 'AI 模型', '画面、文字、人物模型', Icons.memory_rounded),
    _Section('resources', '资源控制', '性能档位、缓存与后台服务', Icons.speed_rounded),
    _Section('duplicates', '重复内容建议', '手动检查整片重复和片段重叠', Icons.compare_outlined),
    _Section('storage', '存储位置', '程序数据目录、分类迁移与内容指纹', Icons.storage_rounded),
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
      appBar: const InlinePageHeader(title: '服务工作台'),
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
  dynamic _cachedData;
  bool _resolved = false;
  @override
  void didUpdateWidget(covariant ManagementSectionScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section != widget.section) {
      _cachedData = null;
      _resolved = false;
      _future = _load();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.section == 'transfers') {
      Future.microtask(() {
        if (!mounted) return;

        unawaited(
          ref
              .read(offlineDownloadControllerProvider.notifier)
              .reconcileMissingFiles()
              .catchError((Object _) {}),
        );
      });
    }
  }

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
      'files' => api.getDynamic('files'),
      'trash' => api.getDynamic('trash'),
      'sources' => api.getDynamic('sources'),
      'jobs' => api.getDynamic('jobs'),
      'models' => api.getDynamic('models'),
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
    body: widget.section == 'transfers'
        ? _transferBody()
        : FutureBuilder<dynamic>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.done &&
                  !snapshot.hasError) {
                _cachedData = snapshot.data;
                _resolved = true;
              }
              if (!_resolved &&
                  snapshot.connectionState != ConnectionState.done)
                return const Center(child: CircularProgressIndicator());
              if (!_resolved && snapshot.hasError)
                return EmptyState(
                  icon: Icons.cloud_off_outlined,
                  title: '暂时无法载入',
                  message: '${snapshot.error}',
                  action: FilledButton.tonal(
                    onPressed: _reload,
                    child: const Text('重试'),
                  ),
                );
              return Column(
                children: [
                  if (snapshot.hasError)
                    ListTile(
                      leading: const Icon(Icons.cloud_off),
                      title: const Text('刷新失败'),
                      trailing: IconButton(
                        tooltip: '重试刷新',
                        onPressed: _reload,
                        icon: const Icon(Icons.refresh),
                      ),
                    ),
                  Expanded(child: _body(context, _cachedData)),
                ],
              );
            },
          ),
  );

  Widget _transferBody() {
    return TransferCenter(
      serverDownloads: const [],
      downloadError: null,
      onReload: _reload,
    );
  }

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
    if (widget.section == 'storage') return const StorageLocationsControls();
    if (widget.section == 'server-transfers')
      return const ServerTransfersPanel();
    if (widget.section == 'transfers') {
      final groups = asJsonMap(data);
      return TransferCenter(
        serverDownloads: asJsonList(groups['downloads']),
        downloadError: groups['download_error']?.toString(),
        onReload: _reload,
      );
    }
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
          const SizedBox(height: 14),
          if (videos.isEmpty)
            const EmptyState(icon: Icons.history_rounded, title: '还没有观看记录')
          else
            MediaGrid(
              items: videos,
              api: ref.read(apiProvider),
              onLongPress: (video) => showVideoActions(context, ref, video),
            ),
        ],
      );
    }
    if (widget.section == 'resources')
      return _ResourceBody(data: asJsonMap(data), onChanged: _updateResources);
    if (widget.section == 'diagnostics')
      return _DiagnosticsBody(data: asJsonMap(data));
    if (widget.section == 'backups')
      return _BackupsBody(
        data: data is List ? data : const [],
        onCreate: _newBackup,
      );
    if (widget.section == 'models')
      return _ModelStatusBody(data: asJsonMap(data));
    final rows = [..._flattenRows(data)];
    if (rows.isEmpty)
      return EmptyState(icon: spec.icon, title: _emptyTitle(widget.section));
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
    final title = row['kind'] == 'media_delete'
        ? '删除媒体与合集'
        : '${row['video_title'] ?? row['media_title'] ?? row['name'] ?? row['label'] ?? row['filename'] ?? row['display_name'] ?? _jobName(row['kind'])}';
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
    if (widget.section == 'activity' || widget.section == 'jobs') {
      final message = '${row['message'] ?? row['error'] ?? ''}'
          .split('\n')
          .first;
      return message.length > 100 ? '${message.substring(0, 100)}…' : message;
    }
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
    return parts.isEmpty ? '' : parts.join(' · ');
  }

  void _rowAction(Map<String, dynamic> row) {
    if (widget.section == 'tag-suggestions') {
      _decideSuggestion(row, true);
      return;
    }
    showAppBottomSheet<void>(
      context: context,
      scrollBody: true,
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
              if (widget.section == 'activity' || widget.section == 'jobs')
                ExpansionTile(
                  title: const Text('技术详情'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: SelectableText(
                        const JsonEncoder.withIndent('  ').convert(row),
                      ),
                    ),
                  ],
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

  void _reload() {
    if (widget.section == 'transfers') {
      ref.read(transferFeedProvider.notifier).refreshNow();
    } else {
      setState(() => _future = _load());
    }
  }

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
        scrollable: true,
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
        scrollable: true,
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
              scrollable: true,
              titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
        scrollable: true,
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
                    value: data['cpu_percent'] is num
                        ? '${data['cpu_percent']}%'
                        : '不可用',
                  ),
                ),
                Expanded(
                  child: _MiniMetric(label: '内存', value: _memoryUsage(data)),
                ),
                Expanded(
                  child: _MiniMetric(
                    label: 'GPU',
                    value: asJsonMap(data['gpu'])['utilization_percent'] is num
                        ? '${asJsonMap(data['gpu'])['utilization_percent']}%'
                        : '不可用',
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
            title: 'AI 与扫描',
            subtitle: data['manual_pause'] == true ? '已暂停' : '运行中',
            trailing: Switch.adaptive(
              value: data['manual_pause'] != true,
              onChanged: (value) => onChanged({'manual_pause': !value}),
            ),
          ),
          AppListTile(
            icon: Icons.sync_alt,
            title: '上传、转存与下载',
            subtitle: data['manual_transfer_pause'] == true ? '已暂停' : '运行中',
            trailing: Switch.adaptive(
              value: data['manual_transfer_pause'] != true,
              onChanged: (value) =>
                  onChanged({'manual_transfer_pause': !value}),
            ),
          ),
          AppListTile(
            icon: Icons.cleaning_services_outlined,
            title: '远程缓存',
            subtitle: '${asJsonMap(data['remote_cache'])['bytes'] ?? '暂无用量数据'}',
          ),
          AppListTile(
            icon: Icons.dns_outlined,
            title: 'Rclone 后台进程',
            subtitle:
                '${asJsonMap(data['rclone'])['active_count'] ?? asJsonMap(data['rclone'])['running'] ?? '暂无状态数据'}',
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
        if (AndroidTransferHost.supported) ...[
          const SectionHeading(title: '本机后台传输'),
          Consumer(
            builder: (context, ref, _) {
              final diagnostics = ref.watch(
                transferSnapshotProvider.select(
                  (snapshot) =>
                      SnapshotValue(snapshot.valueOrNull?['diagnostics']),
                ),
              );
              final events = (diagnostics.value as List? ?? []).reversed
                  .take(12)
                  .toList();
              return GroupSurface(
                children: events.isEmpty
                    ? [const AppListTile(icon: Icons.sync, title: '暂无后台运行记录')]
                    : [
                        for (final event in events)
                          AppListTile(
                            icon: Icons.sync,
                            title: '${event['event']}',
                            subtitle:
                                '${DateTime.fromMillisecondsSinceEpoch((event['at'] as num).toInt()).toLocal()} · ${event['detail']}',
                          ),
                      ],
              );
            },
          ),
        ],
        const SectionHeading(title: '核心服务'),
        GroupSurface(
          children: rows.isEmpty
              ? [
                  const AppListTile(
                    icon: Icons.check_circle_outline_rounded,
                    title: '暂无诊断摘要',
                    subtitle: '未返回可显示的状态',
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

class _BackupsBody extends ConsumerWidget {
  const _BackupsBody({required this.data, required this.onCreate});
  final List<dynamic> data;
  final VoidCallback onCreate;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
                      backups.any((row) => row['status'] == 'completed')
                          ? '已有可下载备份'
                          : backups.any((row) => row['status'] == 'failed')
                          ? '备份失败'
                          : backups.isEmpty
                          ? '尚无备份'
                          : '备份处理中',
                      style: context.text.titleMedium,
                    ),
                    Text(
                      status['can_restore'] == true ? '当前实例可恢复备份' : '恢复需使用空实例',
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
            message: '创建备份后可下载',
          )
        else
          GroupSurface(
            children: backups
                .map(
                  (row) => AppListTile(
                    icon: Icons.description_outlined,
                    title: '${row['filename'] ?? row['id']}',
                    subtitle:
                        '${row['scope'] ?? 'full'} · ${_backupStatus(row)}',
                    onTap: row['status'] == 'completed'
                        ? () => showBackupDownload(
                            context,
                            ref.read(apiProvider),
                            row,
                          )
                        : null,
                  ),
                )
                .toList(),
          ),
      ],
    );
  }
}

class TransferCenter extends ConsumerStatefulWidget {
  const TransferCenter({
    super.key,
    required this.serverDownloads,
    required this.downloadError,
    required this.onReload,
  });

  final List<Map<String, dynamic>> serverDownloads;
  final String? downloadError;
  final VoidCallback onReload;

  @override
  ConsumerState<TransferCenter> createState() => _TransferCenterState();
}

class _TransferCenterState extends ConsumerState<TransferCenter> {
  String _tab = 'uploads';
  String _filter = 'all';
  bool _picking = false, _selecting = false, _busy = false;
  final _selected = <String>{};
  List<UploadRow> _allUploads = [];
  List<Map<String, dynamic>> _allDownloads = [];
  List<UploadRow> _visibleUploads = [];
  List<Map<String, dynamic>> _visibleDownloads = [];

  String _downloadKey(Map<String, dynamic> row) =>
      '${row['type']}:${row['id']}';
  bool _matches(String status) => switch (_filter) {
    'failed' => {
      'failed',
      'schedule_failed',
      'error',
      'missing',
    }.contains(status),
    'history' => {'completed', 'cancelled'}.contains(status),
    'active' => !{
      'failed',
      'schedule_failed',
      'error',
      'missing',
      'completed',
      'cancelled',
    }.contains(status),
    _ => true,
  };
  void _select(String id) => setState(() {
    _selecting = true;
    if (!_selected.add(id)) _selected.remove(id);
  });

  @override
  Widget build(BuildContext context) {
    ref.watch(
      transferFeedProvider.select(
        (feed) => SnapshotValue([
          feed.error,
          feed.engineError,
          feed.loading,
          for (final row in feed.uploads) row.structure,
        ]),
      ),
    );
    final feed = ref.read(transferFeedProvider);
    ref.watch(
      transferDownloadPageProvider.select(
        (rows) => SnapshotValue([
          for (final row in rows.valueOrNull?.items ?? const [])
            [
              row.videoId,
              row.title,
              row.status,
              row.totalBytes,
              row.error,
              row.localPath,
            ],
        ]),
      ),
    );
    final downloadPage = ref.read(transferDownloadPageProvider).valueOrNull;
    final offline = downloadPage?.items ?? const <OfflineEntry>[];
    final downloads = offline.map(_offlineDownloadRow).toList();
    _allUploads = List.of(feed.uploads);
    _allDownloads = List.of(downloads);
    _visibleUploads = feed.uploads
        .where((row) => _matches(row.status))
        .toList();
    _visibleDownloads = downloads
        .where((row) => _matches('${row['status'] ?? row['phase']}'))
        .toList();
    final error = _tab == 'uploads'
        ? (feed.error ?? feed.engineError)
        : widget.downloadError;
    final count = _tab == 'uploads'
        ? _visibleUploads.length
        : _visibleDownloads.length;
    final failed = feed.uploads.any((row) => row.failed) || _hasMoreUploads;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          sliver: SliverToBoxAdapter(
            child: Column(
              children: [
                SegmentedButton<String>(
                  segments: [
                    ButtonSegment(
                      value: 'uploads',
                      icon: const Icon(Icons.upload),
                      label: Text('上传 ${feed.uploads.length}'),
                    ),
                    ButtonSegment(
                      value: 'downloads',
                      icon: const Icon(Icons.download),
                      label: Text('下载 ${downloads.length}'),
                    ),
                  ],
                  selected: {_tab},
                  showSelectedIcon: false,
                  onSelectionChanged: (value) => setState(() {
                    _tab = value.first;
                    _selected.clear();
                    _selecting = false;
                  }),
                ),
                Consumer(
                  builder: (context, ref, _) {
                    final selected = ref.watch(
                      transferSnapshotProvider.select(
                        (snapshot) => SnapshotValue(
                          snapshot.valueOrNull?[_tab == 'uploads'
                              ? 'uploadProgress'
                              : 'downloadProgress'],
                        ),
                      ),
                    );
                    final summary = selected.value as Map?;
                    if (summary == null || (summary['count'] as num? ?? 0) <= 0)
                      return const SizedBox.shrink();
                    return Column(
                      children: [
                        const SizedBox(height: 12),
                        Text(
                          '本机${_tab == 'uploads' ? '上传' : '下载'}本批 ${summary['count']} 项 · '
                          '${summary['indeterminate'] == true ? '准备中' : '${summary['percent']}%'}'
                          '${(summary['failed'] as num? ?? 0) > 0 ? ' · ${summary['failed']} 项失败' : ''}',
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: summary['indeterminate'] == true
                              ? null
                              : (summary['percent'] as num).toDouble() / 100,
                        ),
                      ],
                    );
                  },
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (final action in ['pause', 'resume', 'retry'])
                      IconButton(
                        tooltip: {
                          'pause': '全部暂停',
                          'resume': '全部继续',
                          'retry': '重试失败项',
                        }[action],
                        onPressed: !_busy && _hasAllAction(action)
                            ? () => _allAction(action)
                            : null,
                        icon: Icon(_actionIcon(action)),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final entry in {
                              'all': '全部',
                              'active': '进行中',
                              'failed': '失败',
                              'history': '历史',
                            }.entries)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(entry.value),
                                  selected: _filter == entry.key,
                                  onSelected: (_) async {
                                    setState(() {
                                      _filter = entry.key;
                                      _selected.clear();
                                    });
                                    if (AndroidTransferHost.supported) {
                                      ref
                                              .read(
                                                transferDownloadFilterProvider
                                                    .notifier,
                                              )
                                              .state =
                                          entry.key;
                                      ref
                                              .read(
                                                transferDownloadLimitProvider
                                                    .notifier,
                                              )
                                              .state =
                                          100;
                                      await ref
                                          .read(deviceUploadProvider.notifier)
                                          .setTaskFilter(entry.key);
                                      if (mounted)
                                        await ref
                                            .read(transferFeedProvider.notifier)
                                            .refresh();
                                    }
                                  },
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (AndroidTransferHost.supported)
                      IconButton(
                        tooltip: '传输网络设置',
                        icon: const Icon(Icons.wifi),
                        onPressed: () => showAppBottomSheet<void>(
                          context: context,
                          scrollBody: true,
                          useSafeArea: true,
                          isScrollControlled: true,
                          builder: (_) => const Padding(
                            padding: EdgeInsets.all(12),
                            child: TransferNetworkPolicy(),
                          ),
                        ),
                      ),
                    PopupMenuButton<String>(
                      tooltip: '清理任务',
                      enabled: !_busy,
                      icon: const Icon(Icons.cleaning_services_outlined),
                      onSelected: _clearTasks,
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'all', child: Text('清理所有任务')),
                        PopupMenuItem(
                          value: 'completed',
                          child: Text('清理已完成任务'),
                        ),
                        PopupMenuItem(value: 'failed', child: Text('清理失败任务')),
                      ],
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        _selecting = !_selecting;
                        _selected.clear();
                      }),
                      child: Text(_selecting ? '完成' : '多选'),
                    ),
                  ],
                ),
                if (_selecting)
                  Row(
                    children: [
                      TextButton(
                        onPressed: () async {
                          await _loadAllLocalTasks();
                          if (!mounted) return;
                          setState(() {
                            _selected.clear();
                            _selected.addAll(
                              _tab == 'uploads'
                                  ? _visibleUploads.map((row) => row.key)
                                  : _visibleDownloads.map(_downloadKey),
                            );
                          });
                        },
                        child: const Text('全选'),
                      ),
                      Expanded(child: Text('已选 ${_selected.length} 项')),
                      PopupMenuButton<String>(
                        enabled: !_busy && _selected.isNotEmpty,
                        tooltip: '批量操作',
                        onSelected: _bulkAction,
                        itemBuilder: (_) => [
                          for (final entry in {
                            'pause': '暂停',
                            'resume': '继续',
                            'retry': '重试',
                            'cancel': '取消',
                            'delete': '清理上传记录',
                            'clearHistory': '清理下载记录',
                          }.entries)
                            if ((_tab == 'uploads'
                                ? _allUploads
                                      .where((r) => _selected.contains(r.key))
                                      .any(
                                        (r) => _uploadActions(
                                          r,
                                        ).contains(entry.key),
                                      )
                                : _allDownloads
                                      .where(
                                        (r) =>
                                            _selected.contains(_downloadKey(r)),
                                      )
                                      .any(
                                        (r) => _downloadActions(
                                          r,
                                        ).contains(entry.key),
                                      )))
                              PopupMenuItem(
                                value: entry.key,
                                child: Row(
                                  children: [
                                    Icon(_actionIcon(entry.key)),
                                    const SizedBox(width: 12),
                                    Text(entry.value),
                                  ],
                                ),
                              ),
                        ],
                        icon: const Icon(Icons.playlist_add_check),
                      ),
                    ],
                  ),
                if (_tab == 'uploads' && failed && !_selecting)
                  Align(
                    alignment: Alignment.centerRight,
                    child: PopupMenuButton<String>(
                      tooltip: '失败任务操作',
                      onSelected: (action) async {
                        if (action == 'retry') await _retryFailures(feed);
                        if (action == 'reselect') await _reselectFailures();
                        if (action == 'copy') {
                          await Clipboard.setData(
                            ClipboardData(
                              text: feed.uploads
                                  .where((row) => row.failed)
                                  .map(
                                    (row) =>
                                        '${row.filename}\t${row.error ?? "失败"}',
                                  )
                                  .join('\n'),
                            ),
                          );
                          if (context.mounted) showMessage(context, '失败清单已复制');
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'retry', child: Text('重试失败项')),
                        PopupMenuItem(value: 'reselect', child: Text('批量重新选择')),
                        PopupMenuItem(value: 'copy', child: Text('复制失败清单')),
                      ],
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('处理失败任务'),
                      ),
                    ),
                  ),
                if (error?.isNotEmpty == true)
                  ListTile(
                    leading: const Icon(Icons.cloud_off),
                    title: const Text('刷新失败'),
                    subtitle: Text(error!, maxLines: 2),
                    trailing: IconButton(
                      onPressed: _reload,
                      icon: const Icon(Icons.refresh),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (count == 0)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.swap_vert,
              title: '没有符合条件的任务',
              message: '切换分类或添加视频',
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            sliver: SliverList.builder(
              itemCount: count,
              itemBuilder: (context, index) => _tab == 'uploads'
                  ? _liveUploadTile(_visibleUploads[index])
                  : _liveDownloadTile(_visibleDownloads[index]),
            ),
          ),
        if (_tab == 'uploads' && _hasMoreUploads)
          SliverToBoxAdapter(
            child: TextButton(
              onPressed: () async {
                await ref.read(deviceUploadProvider.notifier).loadMoreTasks();
                if (mounted)
                  await ref.read(transferFeedProvider.notifier).refresh();
              },
              child: const Text('加载更多上传任务'),
            ),
          ),
        if (_tab == 'downloads' && (downloadPage?.hasMore ?? false))
          SliverToBoxAdapter(
            child: TextButton(
              onPressed: () {
                ref.read(transferDownloadLimitProvider.notifier).state += 100;
              },
              child: const Text('加载更多下载任务'),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _liveUploadTile(UploadRow initial) => Consumer(
    key: ValueKey(initial.key),
    builder: (context, ref, _) {
      final row = ref.watch(
        transferFeedProvider.select((feed) {
          for (final row in feed.uploads) {
            if (row.key == initial.key) return row;
          }
          return initial;
        }),
      );
      return _uploadTile(row);
    },
  );

  Widget _liveDownloadTile(Map<String, dynamic> row) => Consumer(
    key: ValueKey(_downloadKey(row)),
    builder: (context, ref, _) {
      if (row['type'] != 'offline_download') return _downloadTile(row);
      final selected = ref.watch(
        transferSnapshotProvider.select(
          (snapshot) => SnapshotValue(
            (snapshot.valueOrNull?['downloadLive'] as Map?)?[row['id']],
          ),
        ),
      );
      final live = selected.value as Map?;
      final current = {...row};
      if (live != null) {
        final size = (live['size'] as num?) ?? row['size_bytes'] as num? ?? 0;
        final done = (live['done'] as num?) ?? 0;
        current.addAll({
          'size_bytes': size,
          'bytes_downloaded': done,
          'download_speed': live['bytesPerSecond'],
          'progress': size > 0 ? (done / size).clamp(0.0, 1.0) : 0.0,
        });
      }
      return FutureBuilder<Map<String, dynamic>?>(
        future: ref
            .read(offlineDatabaseProvider)
            .transferContext('download', '${row['id']}'),
        builder: (_, snapshot) {
          final payload =
              jsonDecode('${snapshot.data?['payload'] ?? '{}'}') as Map;
          return _downloadTile({
            ...current,
            'actual_transport':
                live?['actual_transport'] ??
                payload['actual_transport'] ??
                'unknown',
          });
        },
      );
    },
  );

  Widget _uploadTile(UploadRow row) {
    final label = row.deduplicated
        ? '已存在'
        : row.status == 'hashing'
        ? '查重中'
        : _uploadStatusLabel(row);
    final summary = <String>[
      row.byteProgressUnknown
          ? '${row.sizeBytes > 0 ? formatTransferSize(row.sizeBytes) : '大小未知'} · 云端转存中'
          : transferByteLabel(row.bytesSent, row.sizeBytes),
      label,
      if (!row.byteProgressUnknown &&
          (row.status == 'uploading' ||
              row.status == 'receiving' ||
              row.status == 'transferring'))
        transferSpeedLabel(row.bytesPerSecond, row.bytesSent, row.sizeBytes),
    ];
    final quick = row.canPause
        ? 'pause'
        : row.canResume && !row.requiresReselect
        ? 'resume'
        : row.canRetry
        ? 'retry'
        : null;
    return TransferTile(
      key: ValueKey(row.key),
      title: row.displayName,
      subtitle: summary.join(' · '),
      cover: TransferCover(
        api: ref.read(apiProvider),
        url: row.thumbnailUrl,
        videoId: row.videoId,
        uploadId: row.uploadId,
        taskKey: row.deviceKey,
        localPath: row.localPath?.isNotEmpty == true
            ? row.localPath
            : row.sourcePath,
      ),
      selecting: _selecting,
      selected: _selected.contains(row.key),
      onSelect: () => _select(row.key),
      progress:
          row.active &&
              row.status != 'hashing' &&
              !row.stages.any(
                (stage) =>
                    stage['state'] == 'active' &&
                    stage['indeterminate'] == true,
              )
          ? row.progress
          : null,
      action: quick == null ? null : () => _runUploadAction(row, quick),
      actionIcon: quick == 'pause'
          ? Icons.pause
          : quick == 'retry'
          ? Icons.refresh
          : quick == 'resume'
          ? Icons.play_arrow
          : null,
      actionLabel: quick == 'pause'
          ? '暂停上传'
          : quick == 'retry'
          ? '重试上传'
          : quick == 'resume'
          ? '继续上传'
          : null,
      onTap: () => _openUploadActions(row),
    );
  }

  Set<String> _downloadActions(Map<String, dynamic> row) {
    final status = '${row['status'] ?? row['phase']}';
    final active = {
      'queued',
      'waiting',
      'active',
      'running',
      'downloading',
      'waiting_wifi',
      'waiting_thermal',
      'offline',
      'system_interrupted',
      'waiting_system',
      'schedule_failed',
      'login_required',
    }.contains(status);
    return {
      if (active) 'pause',
      if ({
        'paused',
        'system_interrupted',
        'waiting_system',
        'schedule_failed',
        'login_required',
      }.contains(status))
        'resume',
      if ({
        'failed',
        'schedule_failed',
        'error',
        'missing',
        'cancelled',
      }.contains(status))
        'retry',
      if (active || status == 'paused') 'cancel',
      if ({'completed', 'failed', 'cancelled'}.contains(status)) 'clearHistory',
      if (row['type'] == 'offline_download') 'delete',
    };
  }

  Widget _downloadTile(Map<String, dynamic> row) {
    final status = '${row['status'] ?? row['phase']}';
    final actions = _downloadActions(row);
    final quick = actions.contains('pause')
        ? 'pause'
        : actions.contains('resume')
        ? 'resume'
        : actions.contains('retry')
        ? 'retry'
        : null;
    final size = row['size_bytes'] ?? row['total_bytes'];
    final progress = row['progress'] is num
        ? (row['progress'] as num).toDouble().clamp(0.0, 1.0)
        : null;
    final key = _downloadKey(row);
    return TransferTile(
      transport: row['type'] == 'offline_download'
          ? '${row['actual_transport'] ?? 'unknown'}'
          : null,
      key: ValueKey(key),
      title:
          '${row['name'] ?? row['filename'] ?? row['display_name'] ?? '下载任务'}',
      subtitle: [
        transferByteLabel(
          (row['transfer_done_bytes'] ??
                  row['bytes_downloaded'] ??
                  row['completed_bytes'] ??
                  0)
              as num,
          (row['transfer_total_bytes'] ?? size) as num?,
        ),
        if (status == 'downloading' || status == 'transferring')
          transferSpeedLabel(
            (row['transfer_speed'] ?? row['download_speed']) as num?,
            (row['transfer_done_bytes'] ??
                    row['bytes_downloaded'] ??
                    row['completed_bytes'] ??
                    0)
                as num,
            (row['transfer_total_bytes'] ?? size) as num?,
          ),
        _statusLabel(status),
        row['type'] == 'offline_download' ? '本机' : 'NAS',
      ].join(' · '),
      cover: TransferCover(
        api: ref.read(apiProvider),
        url: row['thumbnail_url']?.toString(),
        videoId: row['video_id']?.toString(),
        localPath: row['local_path']?.toString(),
      ),
      selecting: _selecting,
      selected: _selected.contains(key),
      onSelect: () => _select(key),
      progress: actions.contains('pause') ? progress : null,
      action: quick == null ? null : () => _runDownloadAction(row, quick),
      actionIcon: quick == 'pause'
          ? Icons.pause
          : quick == 'retry'
          ? Icons.refresh
          : quick == 'resume'
          ? Icons.play_arrow
          : null,
      actionLabel: quick == 'pause'
          ? '暂停下载'
          : quick == 'retry'
          ? '重试下载'
          : quick == 'resume'
          ? '继续下载'
          : null,
      onMore: () => _openDownloadActions(row),
      onTap: () {
        if (row['video_id'] != null) {
          _playOffline(row);
        } else {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('视频尚未入库，暂时无法播放')));
        }
      },
    );
  }

  void _reload() {
    ref.read(transferFeedProvider.notifier).refreshNow();
    widget.onReload();
  }

  Future<void> _openUploadActions(UploadRow row) async {
    final action = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .85,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppListTile(
                  icon: row.isDevice
                      ? Icons.phone_iphone_rounded
                      : Icons.dns_outlined,
                  title: row.displayName,
                  subtitle: _uploadStatusLabel(row),
                ),
                if (row.stageLabel?.isNotEmpty == true &&
                    row.stageLabel != _uploadStatusLabel(row))
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(row.stageLabel!),
                  ),
                if (row.active && !row.byteProgressUnknown)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: LinearProgressIndicator(
                      value: row.sizeBytes > 0
                          ? (row.bytesSent / row.sizeBytes).clamp(0.0, 1.0)
                          : null,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    children: [
                      Text(
                        row.byteProgressUnknown
                            ? formatTransferSize(row.sizeBytes)
                            : transferByteLabel(row.bytesSent, row.sizeBytes),
                      ),
                      if (row.active && !row.byteProgressUnknown)
                        Text(
                          transferSpeedLabel(
                            row.bytesPerSecond,
                            row.bytesSent,
                            row.sizeBytes,
                          ),
                        ),
                    ],
                  ),
                ),
                if (row.error?.isNotEmpty == true)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SelectableText(row.error!),
                  ),
                ExpansionTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('文件信息'),
                  children: [
                    ListTile(
                      title: const Text('文件名'),
                      subtitle: SelectableText(row.filename),
                    ),
                    if (row.sourcePath.isNotEmpty)
                      ListTile(
                        title: const Text('来源路径'),
                        subtitle: SelectableText(row.sourcePath),
                      ),
                  ],
                ),
                if (AndroidTransferHost.supported && row.isDevice)
                  ExpansionTile(
                    leading: const Icon(Icons.wifi),
                    title: const Text('网络策略'),
                    children: [
                      TransferNetworkPolicy(
                        kind: 'upload',
                        taskKey: row.deviceKey,
                      ),
                    ],
                  ),
                if (row.stages.isNotEmpty) _stageBreakdown(row),
                MediaReadiness(
                  videoId: row.videoId,
                  onTasks: () {
                    Navigator.pop(sheetContext);
                    context.push('/manage/jobs');
                  },
                ),
                if (row.videoId?.isNotEmpty == true ||
                    row.localPath?.isNotEmpty == true)
                  AppListTile(
                    icon: Icons.play_circle_outline_rounded,
                    title: row.deduplicated ? '打开已有视频' : '打开视频',
                    onTap: () => Navigator.pop(sheetContext, 'open_video'),
                  ),
                if (row.deduplicated)
                  const AppListTile(
                    icon: Icons.bolt_rounded,
                    title: 'SHA-256 安全秒传',
                    subtitle: '服务器已存在相同内容，未重复传输',
                  ),
                if ({'completed', 'failed', 'cancelled'}.contains(row.status))
                  AppListTile(
                    icon: Icons.delete_outline,
                    title: '清理任务记录',
                    subtitle: '清理任务与暂存文件，保留原文件和已入库媒体',
                    onTap: () => Navigator.pop(sheetContext, 'delete'),
                  ),
                if (row.isDevice && row.canPause)
                  AppListTile(
                    icon: Icons.pause_rounded,
                    title: '暂停上传',
                    subtitle: '保留上传记录与服务器已接收的分块',
                    onTap: () => Navigator.pop(sheetContext, 'pause'),
                  ),
                if (row.isDevice && row.canResume && !row.requiresReselect)
                  AppListTile(
                    icon: Icons.play_arrow_rounded,
                    title: row.failed ? '重试上传' : '继续上传',

                    onTap: () => Navigator.pop(sheetContext, 'resume'),
                  ),
                if (row.isDevice && row.requiresReselect)
                  AppListTile(
                    icon: Icons.folder_open_rounded,
                    title: '重新选择文件',

                    onTap: () => Navigator.pop(sheetContext, 'reselect'),
                  ),
                if (row.isDevice && row.canCancel)
                  AppListTile(
                    icon: Icons.delete_outline_rounded,
                    iconColor: sheetContext.colors.error,
                    title: '取消并清理',
                    subtitle: '删除服务器已接收的分块，释放暂存空间',
                    onTap: () => Navigator.pop(sheetContext, 'cancel'),
                  ),
                if (!row.isDevice && row.canRetry)
                  AppListTile(
                    icon: Icons.restart_alt_rounded,
                    title: '重试转存',
                    subtitle: '服务器已保留完整文件，无需重新上传',
                    onTap: () => Navigator.pop(sheetContext, 'retry_server'),
                  ),
                if (!row.isDevice && row.requiresReselect)
                  const AppListTile(
                    icon: Icons.error_outline_rounded,
                    title: '需要重新上传源文件',
                    subtitle: '服务器上的暂存副本已不可用',
                  ),
                if (!row.isDevice && row.canCancel)
                  AppListTile(
                    icon: Icons.delete_outline_rounded,
                    iconColor: sheetContext.colors.error,
                    title: '取消服务器任务',
                    onTap: () => Navigator.pop(sheetContext, 'cancel_server'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'open_video') {
      final sources = <String, String>{};
      final queue = _visibleUploads
          .where(
            (r) =>
                r.videoId?.isNotEmpty == true ||
                (r.localPath?.isNotEmpty ?? false),
          )
          .map((r) {
            final id = r.videoId?.isNotEmpty == true
                ? r.videoId!
                : 'upload:${r.key}';
            if (r.localPath?.isNotEmpty == true) sources[id] = r.localPath!;
            return VideoRecord(
              id: id,
              title: r.title.isEmpty ? r.filename : r.title,
              durationMs: 0,
              thumbnailUrl: r.thumbnailUrl,
            );
          })
          .toList();
      final id = row.videoId?.isNotEmpty == true
          ? row.videoId!
          : 'upload:${row.key}';
      final video =
          queue.where((r) => r.id == id).firstOrNull ??
          VideoRecord(id: id, title: row.filename, durationMs: 0);
      context.push(
        '/player/${Uri.encodeComponent(video.id)}',
        extra: PlaybackListEntry(
          video,
          queue,
          origin: 'uploads',
          localSources: sources,
        ),
      );
      return;
    }
    if (action == 'reselect') {
      if (row.deviceKey != null) await _reselect(row.deviceKey!);
      return;
    }
    await _runUploadAction(
      row,
      action == 'retry_server'
          ? 'retry'
          : action == 'cancel_server'
          ? 'cancel'
          : action,
    );
  }

  Widget _stageBreakdown(UploadRow row) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final stage in row.stages)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '${_stageMark('${stage['state']}')} ${stage['label'] ?? ''}'
              '${stage['state'] == 'active' && stage['indeterminate'] != true && stage['progress'] is num ? ' · ${((stage['progress'] as num) * 100).round()}%' : ''}',
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    ),
  );

  static String _stageMark(String state) => switch (state) {
    'completed' => '✓',
    'active' => '▶',
    'failed' => '✕',
    'cancelled' => '—',
    _ => '·',
  };

  Map<String, dynamic> _offlineDownloadRow(OfflineEntry item) => {
    'id': item.videoId,
    'video_id': item.videoId,
    'type': 'offline_download',
    'name': item.title,
    'status': item.status,
    'progress': (item.totalBytes ?? 0) <= 0
        ? 0.0
        : (item.bytesDownloaded / item.totalBytes!).clamp(0.0, 1.0),
    'size_bytes': item.totalBytes,
    'bytes_downloaded': item.bytesDownloaded,
    'error': item.error,
    'local_path': item.status == 'completed' ? item.localPath : null,
  };
  bool get _hasMoreUploads =>
      AndroidTransferHost.supported &&
      ref.read(deviceUploadProvider.notifier).hasMoreTasks;

  Future<void> _loadAllLocalTasks({bool all = false}) async {
    if (!AndroidTransferHost.supported) return;
    final engine = ref.read(deviceUploadProvider.notifier);
    if (engine.remote == null) return;
    if (_tab == 'uploads' || all) {
      if (all) await engine.setTaskFilter('all');
      await engine.loadAllTasks();
      if (!mounted) return;
      await ref.read(transferFeedProvider.notifier).refresh();
      if (!mounted) return;
      _allUploads = List.of(ref.read(transferFeedProvider).uploads);
      _visibleUploads = _allUploads
          .where((row) => _matches(row.status))
          .toList();
    }
    if (_tab == 'downloads' || all) {
      if (all) ref.read(transferDownloadFilterProvider.notifier).state = 'all';
      ref.read(transferDownloadLimitProvider.notifier).state = 1 << 30;
      final page = await ref.read(transferDownloadPageProvider.future);
      if (!mounted) return;
      _allDownloads = page.items.map(_offlineDownloadRow).toList();
      _visibleDownloads = _allDownloads
          .where((r) => _matches('${r['status']}'))
          .toList();
    }
  }

  Future<void> _retryFailures(TransferFeedState feed) async {
    await _loadAllLocalTasks(all: true);
    if (!mounted) return;
    feed = ref.read(transferFeedProvider);
    final engine = ref.read(deviceUploadProvider.notifier);
    final errors = <String>[];
    Set<String> handled;
    try {
      handled = await _bulkDeviceUploads(
        feed.uploads.where((r) => r.failed).toList(),
        'retry',
      );
    } catch (error) {
      if (mounted) showMessage(context, '批量重试未全部完成：$error', error: true);
      _reload();
      return;
    }
    for (final row in feed.uploads.where((row) => row.failed)) {
      if (handled.contains(row.key)) continue;
      try {
        if (row.deviceKey != null && !row.requiresReselect) {
          await engine.resume(row.deviceKey!);
        } else if (row.canRetry && row.uploadId != null) {
          await engine.retryServerTask(row.uploadId!);
        }
      } on Object catch (error) {
        errors.add('${row.filename}：$error');
      }
    }
    if (mounted && errors.isNotEmpty)
      showMessage(context, errors.join('；'), error: true);
    _reload();
  }

  Future<void> _reselectFailures() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'mp4',
          'mkv',
          'mov',
          'avi',
          'webm',
          'm4v',
          '3gp',
          'mpeg',
          'mpg',
          'ts',
          'mts',
          'm2ts',
          'wmv',
          'flv',
          'vob',
          'ogv',
          'asf',
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'bmp',
          'tif',
          'tiff',
          'heic',
          'heif',
        ],
      );
      final errors = await ref
          .read(deviceUploadProvider.notifier)
          .reselectFiles(files);
      if (mounted)
        showMessage(
          context,
          errors.isEmpty ? '匹配文件已重新加入上传队列' : errors.join('；'),
          error: errors.isNotEmpty,
        );
    } on Object catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _reselect(String deviceKey) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: [
          'mp4',
          'mkv',
          'mov',
          'avi',
          'webm',
          'm4v',
          '3gp',
          'mpeg',
          'mpg',
          'ts',
          'mts',
          'm2ts',
          'wmv',
          'flv',
          'vob',
          'ogv',
          'asf',
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'bmp',
          'tif',
          'tiff',
          'heic',
          'heif',
        ],
      );
      if (picked == null || !mounted) return;
      await ref.read(deviceUploadProvider.notifier).reselect(deviceKey, picked);
      if (mounted) showMessage(context, '已重新选择文件，继续上传');
    } on ApiException catch (error) {
      if (mounted) showMessage(context, error.message, error: true);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _openDownloadActions(Map<String, dynamic> row) async {
    if (row['type'] == 'offline_download') {
      final owner = await ref
          .read(offlineDatabaseProvider)
          .transferContext('download', '${row['id']}');
      row = {
        ...row,
        ...Map<String, dynamic>.from(
          jsonDecode('${owner?['payload'] ?? '{}'}') as Map,
        ),
      };
      if (!mounted) return;
    }
    final status = '${row['status'] ?? row['phase']}';
    final actions = _downloadActions(row);
    final action = await showAppBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * .85,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${row['name'] ?? row['filename'] ?? '下载任务'}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                SelectableText(
                  '${transferByteLabel((row['transfer_done_bytes'] ?? row['bytes_downloaded'] ?? row['completed_bytes'] ?? 0) as num, (row['transfer_total_bytes'] ?? row['size_bytes'] ?? row['total_bytes']) as num?)}\n${_statusLabel(status)}${row['error'] == null ? '' : "\n${row['error']}"}',
                ),
                if (row['type'] == 'offline_download') ...[
                  Text(
                    '下载链路：${row['actual_transport'] == 'direct'
                        ? '来源直连'
                        : row['actual_transport'] == 'proxy'
                        ? '服务器中转'
                        : '尚未记录'}',
                  ),
                  if (row['fallback_reason'] != null)
                    Text('切换原因：${row['fallback_reason']}'),
                  if (row['transport_updated_at'] != null)
                    Text('更新时间：${row['transport_updated_at']}'),
                  if (status != 'completed')
                    ListTile(
                      leading: const Icon(Icons.link),
                      title: const Text('重新尝试直连'),
                      onTap: () => Navigator.pop(sheetContext, 'retryDirect'),
                    ),
                ],
                if (AndroidTransferHost.supported &&
                    row['type'] == 'offline_download')
                  ExpansionTile(
                    leading: const Icon(Icons.wifi),
                    title: const Text('网络策略'),
                    children: [
                      TransferNetworkPolicy(
                        kind: 'download',
                        taskKey: '${row['id']}',
                      ),
                    ],
                  ),
                if (status == 'completed' && row['type'] == 'offline_download')
                  ListTile(
                    leading: const Icon(Icons.open_in_new),
                    title: const Text('用其他应用打开'),
                    onTap: () => Navigator.pop(sheetContext, 'openExternal'),
                  ),
                if (status == 'completed' && row['video_id'] != null)
                  ListTile(
                    leading: const Icon(Icons.play_arrow),
                    title: const Text('播放视频'),
                    onTap: () => Navigator.pop(sheetContext, 'play'),
                  ),
                for (final entry in {
                  'pause': '暂停下载',
                  'resume': '继续下载',
                  'retry': '重试下载',
                  'cancel': row['type'] == 'nas_download' ? '取消并移除任务' : '取消下载',
                  'clearHistory': '清理任务记录（保留文件）',
                  'delete': row['type'] == 'offline_download'
                      ? '删除本机缓存与任务'
                      : '删除任务记录',
                }.entries)
                  if (actions.contains(entry.key))
                    ListTile(
                      leading: Icon(_actionIcon(entry.key)),
                      title: Text(entry.value),
                      onTap: () => Navigator.pop(sheetContext, entry.key),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'play') {
      _playOffline(row);
      return;
    }
    await _runDownloadAction(row, action);
  }

  Set<String> _uploadActions(UploadRow row) => {
    if (row.isDevice && row.canPause) 'pause',
    if (row.isDevice && row.canResume && !row.requiresReselect)
      row.failed ? 'retry' : 'resume',
    if (row.canRetry) 'retry',
    if (row.canCancel) 'cancel',
    if ({'completed', 'failed', 'cancelled'}.contains(row.status)) 'delete',
  };
  Future<Set<String>> _bulkDeviceUploads(
    List<UploadRow> rows,
    String action,
  ) async {
    if (!AndroidTransferHost.supported) return {};
    final selected = rows
        .where(
          (r) =>
              r.isDevice &&
              r.deviceKey != null &&
              _uploadActions(r).contains(action),
        )
        .toList();
    final commands = <Map<String, dynamic>>[];
    for (final row in selected) {
      if (action == 'delete' && row.uploadId != null)
        commands.add({
          'action': 'clearServerHistory',
          'uploadId': row.uploadId,
        });
      commands.add({
        'action': action == 'delete'
            ? 'clearHistory'
            : action == 'retry'
            ? 'resume'
            : action,
        'kind': 'upload',
        'key': row.deviceKey,
      });
    }
    await ref.read(deviceUploadProvider.notifier).bulkCommands(commands);
    return selected.map((r) => r.key).toSet();
  }

  Future<void> _performUpload(UploadRow row, String action) async {
    final engine = ref.read(deviceUploadProvider.notifier);
    final key = row.deviceKey;
    if (row.isDevice && key != null) {
      switch (action) {
        case 'pause':
          await engine.pause(key);
        case 'resume':
        case 'retry':
          await engine.resume(key);
        case 'cancel':
          await engine.cancel(key);
        case 'delete':
          final owner = await ref
              .read(offlineDatabaseProvider)
              .transferContext('upload', key);
          if (row.uploadId != null &&
              (owner == null ||
                  owner['server'] == ref.read(apiProvider).serverRoot)) {
            await _discardServerUpload(row.uploadId!);
          }
          await engine.clearHistory(key);
      }
      return;
    }
    final id = row.uploadId;
    if (id == null) return;
    switch (action) {
      case 'retry':
        await engine.retryServerTask(id);
      case 'cancel':
        await engine.cancelServerTask(id);
      case 'delete':
        await _discardServerUpload(id);
    }
  }

  Future<void> _discardServerUpload(String id) async {
    await UploadCoverCache.remove(ref.read(apiProvider).serverRoot ?? '', id);
    if (AndroidTransferHost.supported) {
      await AndroidTransferHost.instance.command(
        'clearServerHistory',
        extra: {'uploadId': id},
      );
      return;
    }
    await ref
        .read(offlineDatabaseProvider)
        .clearLinkedUploadHistory(id, server: ref.read(apiProvider).serverRoot);
    final engine = ref.read(deviceUploadProvider.notifier);
    for (final task
        in engine.tasks
            .where((task) => task.uploadId == id && task.received)
            .toList()) {
      await engine.clearHistory(task.key);
    }
  }

  Future<void> _runUploadAction(UploadRow row, String action) async {
    try {
      await _performUpload(row, action);
    } catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
    }
    if (mounted) _reload();
  }

  Future<void> _performDownload(Map<String, dynamic> row, String action) async {
    final api = ref.read(apiProvider);
    final id = '${row['id']}';
    if (row['type'] == 'offline_download') {
      final engine = ref.read(offlineDownloadControllerProvider.notifier);
      switch (action) {
        case 'pause':
          await engine.pause(id);
        case 'cancel':
          await engine.cancel(id);
        case 'clearHistory':
          await engine.clearHistory(id);
        case 'delete':
          await engine.remove(id);
        case 'resume':
        case 'retry':
          if (AndroidTransferHost.supported) {
            await AndroidTransferHost.instance.command(
              'resume',
              kind: 'download',
              key: id,
            );
            await AndroidTransferHost.instance.schedule();
            final entry = await ref
                .read(offlineDatabaseProvider)
                .transferContext('download', id);
            if (entry != null && entry['payload'] != '{}') return;
          }
          final video = await api.video(id);
          if (mounted)
            unawaited(downloadOfflineWithFallback(context, ref, video));
      }
    } else {
      if (action == 'clearHistory') {
        await api.postMap('downloads/$id/clear-history');
      } else if (action == 'delete' || action == 'cancel') {
        await api.delete('downloads/$id');
      } else {
        await api.postMap('downloads/$id/$action');
      }
    }
  }

  Future<void> _runDownloadAction(
    Map<String, dynamic> row,
    String action,
  ) async {
    if (action == 'retryDirect' && row['type'] == 'offline_download') {
      try {
        final id = '${row['video_id'] ?? row['id']}';
        final controller = ref.read(offlineDownloadControllerProvider.notifier);
        await controller.pause(id);
        final video = await ref.read(apiProvider).video(id, force: true);
        await controller.download(video);
      } catch (error) {
        if (mounted) showMessage(context, '$error', error: true);
      }
      return;
    }
    if (action == 'openExternal' &&
        row['type'] == 'offline_download' &&
        row['status'] == 'completed') {
      await openDownloadedMedia(
        context,
        path: '${row['local_path'] ?? ''}',
        name: '${row['name'] ?? row['filename'] ?? '已下载媒体'}',
      );
      return;
    }
    try {
      await _performDownload(row, action);
    } catch (error) {
      if (mounted) showMessage(context, '$error', error: true);
    }
    if (mounted) widget.onReload();
  }

  Future<void> _clearTasks(String scope) async {
    if (_busy) return;
    setState(() => _busy = true);
    final errors = <String>[];
    var done = 0;
    try {
      await _loadAllLocalTasks(all: true);
      if (!mounted) return;
      // Freeze only this installation's complete local list. Never discover
      // additional work from the global server list during a cleanup action.
      final uploads = List<UploadRow>.from(_allUploads);
      bool matches(String status) =>
          scope == 'all' ||
          (scope == 'completed'
              ? status == 'completed'
              : {
                  'failed',
                  'schedule_failed',
                  'error',
                  'missing',
                }.contains(status));
      final targetUploads = uploads.where((r) => matches(r.status)).toList();
      final targetDownloads = _allDownloads
          .where((r) => matches('${r['status']}'))
          .map((r) => Map<String, dynamic>.of(r))
          .toList();
      final count = targetUploads.length + targetDownloads.length;
      if (!mounted) return;
      if (count == 0) {
        showMessage(context, '没有可清理的任务');
        return;
      }
      final active =
          targetUploads
              .where(
                (r) => !{'completed', 'failed', 'cancelled'}.contains(r.status),
              )
              .length +
          targetDownloads
              .where(
                (r) => !{
                  'completed',
                  'failed',
                  'cancelled',
                  'error',
                  'missing',
                }.contains('${r['status']}'),
              )
              .length;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          title: Text(
            scope == 'all'
                ? '清理所有任务？'
                : scope == 'completed'
                ? '清理已完成任务？'
                : '清理失败任务？',
          ),
          content: Text(
            '将清理 $count 项上传和下载任务记录。${active > 0 ? '其中 $active 项未结束，将先取消。' : ''}已完成的媒体和用户源文件会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('确认清理'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      for (final row in targetUploads) {
        try {
          if (!{'completed', 'failed', 'cancelled'}.contains(row.status))
            await _performUpload(row, 'cancel');
          await _performUpload(row, 'delete');
          done++;
        } catch (error) {
          errors.add('${row.filename}：$error');
        }
        if (!mounted) return;
      }
      for (final row in targetDownloads) {
        try {
          final active = !{
            'completed',
            'failed',
            'cancelled',
            'error',
            'missing',
          }.contains('${row['status']}');
          if (active) await _performDownload(row, 'cancel');
          // NAS cancellation removes its record; offline cancellation preserves it.
          if (!active || row['type'] == 'offline_download')
            await _performDownload(row, 'clearHistory');
          done++;
        } catch (error) {
          errors.add('${row['name'] ?? row['id']}：$error');
        }
        if (!mounted) return;
      }
      if (mounted)
        showMessage(
          context,
          '已清理 $done 项${errors.isEmpty ? '' : '，${errors.length} 项失败：${errors.join('；')}'}',
          error: errors.isNotEmpty,
        );
    } catch (error) {
      if (mounted) showMessage(context, '清理失败：$error', error: true);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _reload();
      }
    }
  }

  static IconData _actionIcon(String action) => switch (action) {
    'pause' => Icons.pause,
    'resume' => Icons.play_arrow,
    'retry' => Icons.refresh,
    'cancel' => Icons.cancel_outlined,
    'delete' => Icons.delete_outline,
    'clearHistory' => Icons.history,
    _ => Icons.more_horiz,
  };
  bool _hasAllAction(String action) => _tab == 'uploads'
      ? _hasMoreUploads ||
            _allUploads.any((row) => _uploadActions(row).contains(action))
      : (ref.read(transferDownloadPageProvider).valueOrNull?.hasMore ??
                false) ||
            _allDownloads.any((row) => _downloadActions(row).contains(action));

  Future<void> _allAction(String action) async {
    if (_busy) return;
    setState(() => _busy = true);
    final errors = <String>[];
    try {
      await _loadAllLocalTasks(all: true);
      if (!mounted) return;
      if (_tab == 'uploads') {
        final handled = await _bulkDeviceUploads(_allUploads, action);
        for (final row in List<UploadRow>.from(_allUploads)) {
          if (handled.contains(row.key) ||
              !_uploadActions(row).contains(action))
            continue;
          try {
            await _performUpload(row, action);
          } catch (e) {
            errors.add('${row.displayName}：$e');
          }
        }
      } else {
        for (final row in List<Map<String, dynamic>>.from(_allDownloads)) {
          if (!_downloadActions(row).contains(action)) continue;
          try {
            await _performDownload(row, action);
          } catch (e) {
            errors.add('${row['name'] ?? row['id']}：$e');
          }
        }
      }
      if (mounted && errors.isNotEmpty)
        showMessage(context, errors.join('；'), error: true);
    } catch (error) {
      if (mounted) showMessage(context, '批量操作未全部完成：$error', error: true);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _reload();
      }
    }
  }

  Future<void> _bulkAction(String action) async {
    if (_busy) return;
    final uploads = _visibleUploads
        .where((row) => _selected.contains(row.key))
        .toList();
    final downloads = _visibleDownloads
        .where((row) => _selected.contains(_downloadKey(row)))
        .toList();
    final uploadTab = _tab == 'uploads';
    setState(() => _busy = true);
    var done = 0, skipped = 0;
    final errors = <String>[];
    try {
      if (uploadTab) {
        final handled = await _bulkDeviceUploads(uploads, action);
        done += handled.length;
        for (final row in uploads) {
          if (handled.contains(row.key)) continue;
          if (!_uploadActions(row).contains(action)) {
            skipped++;
            continue;
          }
          try {
            await _performUpload(row, action);
            done++;
          } catch (error) {
            errors.add('${row.filename}：$error');
          }
        }
      } else {
        for (final row in downloads) {
          if (!_downloadActions(row).contains(action)) {
            skipped++;
            continue;
          }
          try {
            await _performDownload(row, action);
            done++;
          } catch (error) {
            errors.add('${row['name'] ?? row['id']}：$error');
          }
        }
      }
      if (mounted)
        showMessage(
          context,
          '已处理 $done 项${skipped > 0 ? "，$skipped 项当前状态不支持此操作" : ""}${errors.isEmpty ? "" : "；${errors.join('；')}"}',
          error: errors.isNotEmpty,
        );
    } catch (error) {
      if (mounted) showMessage(context, '批量操作未全部完成：$error', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _selected.clear();
        });
        _reload();
      }
    }
  }

  void _playOffline(Map<String, dynamic> row) {
    final items = _visibleDownloads
        .where((r) => r['local_path'] is String && r['video_id'] != null)
        .toList();
    final queue = items
        .map(
          (r) => VideoRecord(
            id: '${r['video_id']}',
            title: '${r['name'] ?? '离线视频'}',
            durationMs: 0,
            thumbnailUrl: r['thumbnail_url'] as String?,
          ),
        )
        .toList();
    final video =
        queue.where((v) => v.id == '${row['video_id']}').firstOrNull ??
        VideoRecord(
          id: '${row['video_id']}',
          title: '${row['name'] ?? '离线视频'}',
          durationMs: 0,
        );
    context.push(
      '/offline/player/${Uri.encodeComponent(video.id)}',
      extra: PlaybackListEntry(
        video,
        queue,
        origin: 'downloads',
        localSources: {
          for (final item in items)
            '${item['video_id']}': '${item['local_path']}',
        },
      ),
    );
  }
}

String _uploadStatusLabel(UploadRow row) => row.deduplicated
    ? '已存在，已跳过上传'
    : switch (row.status) {
        'queued' => row.isDevice ? '排队中' : '等待转存',
        'preparing' => '准备中',
        'hashing' => '正在检查重复文件',
        'creating' => '创建上传会话',
        'checking-session' => '核对续传会话',
        'offline' => '等待联网',
        'waiting_wifi' => '等待 Wi-Fi',
        'waiting_thermal' => '等待设备降温',
        'system_interrupted' => '系统中断',
        'waiting_system' => '等待系统调度',
        'schedule_failed' => '调度失败',
        'login_required' => '需要登录',
        'uploading' => '上传中',
        'verifying' => '校验中',
        'receiving' => '接收中',
        'transferring' => '转存中',
        'indexing' => '入库中',
        'received' => '已接收',
        'paused' => '已暂停',
        'failed' => '失败',
        'completed' => '已完成',
        'cancelled' => '已取消',
        _ => row.status,
      };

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
  'waiting_wifi' => '等待 Wi-Fi',
  'waiting_thermal' => '等待设备降温',
  'offline' => '等待联网',
  'system_interrupted' => '系统中断',
  'waiting_system' => '等待系统调度',
  'schedule_failed' => '调度失败',
  'login_required' => '需要登录',
  'running' => '进行中',
  'downloading' => '下载中',
  'queued' => '排队中',
  'completed' => '已完成',
  'failed' => '失败',
  'missing' => '文件丢失',
  'paused' => '已暂停',
  'active' => '进行中',
  'waiting' => '等待中',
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

String _backupStatus(Map<String, dynamic> row) => switch (row['status']) {
  'completed' => '${row['size_bytes'] ?? 0} 字节 · 下载备份',
  'failed' => '失败：${row['error'] ?? '请重新创建备份'}',
  'running' => '正在创建',
  'queued' => '等待创建',
  _ => '${row['status'] ?? '状态未知'}',
};

class ServerTransfersPanel extends ConsumerStatefulWidget {
  const ServerTransfersPanel({super.key});
  @override
  ConsumerState<ServerTransfersPanel> createState() =>
      _ServerTransfersPanelState();
}

class _ServerTransfersPanelState extends ConsumerState<ServerTransfersPanel> {
  int page = 1, pages = 1;
  List<Map<String, dynamic>> uploads = [], downloads = [];
  String? error;
  Timer? timer;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    Future.microtask(load);
    timer = Timer.periodic(const Duration(seconds: 8), (_) => load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    if (loading) return;
    loading = true;
    try {
      final api = ref.read(apiProvider);
      final values = await Future.wait([
        api.getMap('uploads', query: {'page': page, 'page_size': 20}),
        api.getList('downloads'),
      ]);
      if (!mounted) return;
      final up = values[0] as Map<String, dynamic>;
      setState(() {
        uploads = asJsonList(up['items']);
        pages = (up['pages'] as num?)?.toInt() ?? 1;
        downloads = List<Map<String, dynamic>>.from(values[1] as List);
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      loading = false;
    }
  }

  Future<void> action(String path) async {
    try {
      await ref.read(apiProvider).postMap(path);
      await load();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text('这些任务由 NAS 执行，不计入本机传输列表和总进度。'),
      if (error != null)
        Text(
          error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      TextButton(onPressed: load, child: const Text('刷新服务器任务')),
      const ListTile(title: Text('后台转存')),
      for (final row in uploads)
        ListTile(
          title: Text('${row['filename']}'),
          subtitle: Text(
            '${row['status']} · ${row['message'] ?? row['error'] ?? ''}',
          ),
          trailing: row['status'] == 'failed'
              ? TextButton(
                  onPressed: () => action('uploads/${row['id']}/retry'),
                  child: const Text('重试'),
                )
              : null,
        ),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          TextButton(
            onPressed: page > 1
                ? () {
                    setState(() => page--);
                    load();
                  }
                : null,
            child: const Text('上一页'),
          ),
          Text('$page / $pages'),
          TextButton(
            onPressed: page < pages
                ? () {
                    setState(() => page++);
                    load();
                  }
                : null,
            child: const Text('下一页'),
          ),
        ],
      ),
      const ListTile(title: Text('NAS 离线下载')),
      for (final row in downloads)
        ListTile(
          title: Text('${row['display_name']}'),
          subtitle: Text('${row['status']} · ${row['error'] ?? ''}'),
          trailing: PopupMenuButton<String>(
            onSelected: (v) => action('downloads/${row['id']}/$v'),
            itemBuilder: (_) => [
              if ({
                'queued',
                'downloading',
                'transferring',
              }.contains(row['status']))
                const PopupMenuItem(value: 'pause', child: Text('暂停')),
              if (row['status'] == 'paused')
                const PopupMenuItem(value: 'resume', child: Text('恢复')),
              if (row['status'] == 'failed')
                const PopupMenuItem(value: 'retry', child: Text('重试')),
            ],
          ),
        ),
    ],
  );
}

String _jobName(dynamic kind) => switch (kind) {
  'upload' => '上传',
  'aria2_download' => '服务器下载',
  'scan' => '扫描媒体',
  'index' => '建立索引',
  'media_delete' => '删除媒体与合集',
  'thumbnail' => '生成封面',
  'backup_export' => '导出备份',
  _ => '后台任务',
};

String _memoryUsage(Map<String, dynamic> data) {
  final total = data['memory_total_bytes'];
  final available = data['memory_available_bytes'];
  if (total is! num || total <= 0 || available is! num) return '不可用';
  return '${((total - available) / total * 100).clamp(0, 100).toStringAsFixed(0)}%';
}

class _ModelStatusBody extends StatelessWidget {
  const _ModelStatusBody({required this.data});
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context) {
    final operational = asJsonMap(data['operational_components']);
    final components = asJsonMap(data['components']);
    final health = asJsonMap(data['component_health']);
    final versions = asJsonMap(data['component_versions']);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final item in const [
          ('visual', '画面语义'),
          ('ocr', '文字识别'),
          ('faces', '人物识别'),
        ])
          ListTile(
            title: Text(item.$2),
            subtitle: Text(
              '${asJsonMap(health[item.$1])['message'] ?? versions[item.$1] ?? asJsonMap(components[item.$1])['version'] ?? '暂无版本信息'}',
            ),
            trailing: Text(
              operational[item.$1] == true ||
                      asJsonMap(components[item.$1])['ready'] == true
                  ? '可用'
                  : '未就绪',
            ),
          ),
        ExpansionTile(
          title: const Text('技术详情'),
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SelectableText(
                const JsonEncoder.withIndent('  ').convert(data),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
