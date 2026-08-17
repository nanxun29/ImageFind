import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../theme.dart';
import '../api.dart';
import '../state.dart';
import '../transfer_services.dart';
import '../widgets.dart';

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.index, required this.child});
  final int index;
  final Widget child;

  static const _paths = ['/home', '/search', '/library', '/profile'];
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expanded = MediaQuery.sizeOf(context).width >= 600;
    if (expanded) {
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: [
              NavigationRail(
                selectedIndex: index,
                labelType: NavigationRailLabelType.all,
                leading: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: Column(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: context.colors.primary,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          'IF',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: AppColors.coral,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(48, 48),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        onPressed: () => _showAddSheet(context, ref),
                        tooltip: '添加',
                        icon: const Icon(Icons.add_rounded),
                      ),
                    ],
                  ),
                ),
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home_rounded),
                    label: Text('首页'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.search_rounded),
                    label: Text('搜索'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.video_library_outlined),
                    selectedIcon: Icon(Icons.video_library_rounded),
                    label: Text('资料库'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.person_outline_rounded),
                    selectedIcon: Icon(Icons.person_rounded),
                    label: Text('我的'),
                  ),
                ],
                onDestinationSelected: (value) => context.go(_paths[value]),
              ),
              VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
              Expanded(child: child),
            ],
          ),
        ),
      );
    }
    final selected = index >= 2 ? index + 1 : index;
    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: selected,
        onDestinationSelected: (value) {
          if (value == 2) {
            _showAddSheet(context, ref);
            return;
          }
          context.go(_paths[value > 2 ? value - 1 : value]);
        },
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: '首页',
          ),
          const NavigationDestination(
            icon: Icon(Icons.search_rounded),
            label: '搜索',
          ),
          NavigationDestination(
            icon: Container(
              width: 50,
              height: 38,
              margin: const EdgeInsets.only(top: 2),
              decoration: BoxDecoration(
                color: AppColors.coral,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.add_rounded, color: Colors.white),
            ),
            label: '添加',
          ),
          const NavigationDestination(
            icon: Icon(Icons.video_library_outlined),
            selectedIcon: Icon(Icons.video_library_rounded),
            label: '资料库',
          ),
          const NavigationDestination(
            icon: Icon(Icons.person_outline_rounded),
            selectedIcon: Icon(Icons.person_rounded),
            label: '我的',
          ),
        ],
      ),
    );
  }
}

Future<void> _showAddSheet(BuildContext context, WidgetRef ref) async {
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('添加到 ImageFind', style: sheetContext.text.titleLarge),
          const SizedBox(height: 6),
          Text(
            '选择视频文件、创建服务器下载，或管理媒体来源。',
            style: sheetContext.text.bodyMedium?.copyWith(
              color: sheetContext.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 18),
          GroupSurface(
            children: [
              AppListTile(
                icon: Icons.upload_file_outlined,
                title: '从此设备上传',
                subtitle: '选择视频后创建可恢复的分块上传',
                onTap: () async {
                  Navigator.pop(sheetContext);
                  final result = await FilePicker.pickFile(
                    type: FileType.video,
                  );
                  if (result != null && context.mounted) {
                    try {
                      final sources = await ref
                          .read(apiProvider)
                          .writableSources();
                      if (!context.mounted) return;
                      if (sources.isEmpty) {
                        showMessage(
                          context,
                          '没有可写的数据源，请先在服务工作台中配置。',
                          error: true,
                        );
                        context.push('/manage/sources');
                        return;
                      }
                      final sourceId = sources.length == 1
                          ? '${sources.first['id']}'
                          : await _chooseUploadSource(context, sources);
                      if (sourceId == null || !context.mounted) return;
                      unawaited(
                        ref
                            .read(deviceUploadProvider.notifier)
                            .start(result, sourceId)
                            .catchError((_) {}),
                      );
                      showMessage(context, '${result.name} 已开始上传');
                      context.push('/manage/transfers');
                    } on ApiException catch (error) {
                      if (context.mounted) {
                        showMessage(context, error.message, error: true);
                      }
                    }
                  }
                },
              ),
              AppListTile(
                icon: Icons.link_rounded,
                title: '从链接下载',
                subtitle: '让 NAS 在后台下载远程视频',
                onTap: () {
                  Navigator.pop(sheetContext);
                  context.push('/manage/transfers');
                },
              ),
              AppListTile(
                icon: Icons.dns_outlined,
                title: '管理数据源',
                subtitle: '本地目录、WebDAV 与 AList',
                onTap: () {
                  Navigator.pop(sheetContext);
                  context.push('/manage/sources');
                },
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

Future<String?> _chooseUploadSource(
  BuildContext context,
  List<Map<String, dynamic>> sources,
) => showModalBottomSheet<String>(
  context: context,
  useSafeArea: true,
  builder: (context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 6, 12),
          child: Text('上传到', style: context.text.titleLarge),
        ),
        for (final source in sources)
          AppListTile(
            icon: Icons.dns_outlined,
            title: '${source['name'] ?? '数据源'}',
            subtitle: '${source['kind'] ?? source['driver'] ?? ''}',
            onTap: () => Navigator.pop(context, '${source['id']}'),
          ),
      ],
    ),
  ),
);
