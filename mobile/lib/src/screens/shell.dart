import '../shared_video_inbox.dart';
import '../overlay_sheet.dart';
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../theme.dart';
import '../api.dart';
import '../saf_documents.dart';
import '../state.dart';
import '../upload_engine.dart';
import '../widgets.dart';
import '../scroll_to_top.dart';

class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.navigationShell})
    : previewIndex = null,
      previewChild = null;
  const AppShell.preview({super.key, required int index, required Widget child})
    : navigationShell = null,
      previewIndex = index,
      previewChild = child;

  final StatefulNavigationShell? navigationShell;
  final int? previewIndex;
  final Widget? previewChild;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = navigationShell?.currentIndex ?? previewIndex ?? 0;
    final page = SharedVideoInbox(
      onImport: (rows) => _startDeviceUpload(context, ref, shared: rows),
      child: navigationShell ?? previewChild ?? const SizedBox.shrink(),
    );
    final content = ValueListenableBuilder<bool>(
      valueListenable: ref.watch(apiProvider).networkUnavailable,
      builder: (context, offline, _) => Column(
        children: [
          if (offline)
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.wifi_off, size: 16),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '当前离线，显示本机已有内容',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final api = ref.read(apiProvider);
                        try {
                          if (await api.verifySession()) {
                            api.markNetworkAvailable();
                            api.catalogMemory.clear();
                          } else {
                            await ref
                                .read(sessionProvider.notifier)
                                .bootstrap();
                          }
                        } catch (_) {
                          if (context.mounted)
                            showMessage(context, '仍无法连接，请检查网络后重试');
                        }
                      },
                      child: const Text('重试连接'),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: page),
        ],
      ),
    );
    void selectBranch(int branch) {
      if (branch == index) {
        appScrollToTop.request();
        return;
      }
      if (navigationShell case final shell?) {
        shell.goBranch(branch);
      }
    }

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
                onDestinationSelected: selectBranch,
              ),
              VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
              Expanded(child: content),
            ],
          ),
        ),
      );
    }
    final selected = index >= 2 ? index + 1 : index;
    return Scaffold(
      body: content,
      bottomNavigationBar: NavigationBar(
        key: const ValueKey('primary-navigation-bar'),
        selectedIndex: selected,
        onDestinationSelected: (value) {
          if (value == 2) {
            _showAddSheet(context, ref);
            return;
          }
          final branch = value > 2 ? value - 1 : value;
          selectBranch(branch);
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
  // Resolved before the sheet opens: the sheet builder is not a Consumer, so a
  // provider watched inside it could neither report loading nor rebuild.
  var folderSupported = false;
  try {
    folderSupported = await ref.read(folderUploadSupportedProvider.future);
  } on Object {
    folderSupported = false;
  }
  if (!context.mounted) return;
  await showAppBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) => SingleChildScrollView(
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
                subtitle: '可多选',
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_startDeviceUpload(context, ref));
                },
              ),
              if (Platform.isAndroid)
                AppListTile(
                  icon: Icons.file_open_outlined,
                  title: '从文件管理器上传',
                  subtitle: '长按可多选',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    unawaited(
                      _startDeviceUpload(context, ref, fromFiles: true),
                    );
                  },
                ),
              if (Platform.isAndroid)
                AppListTile(
                  icon: Icons.photo_library_outlined,
                  title: '相册兼容选择',
                  subtitle: '隐私相册未显示时尝试此入口',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    unawaited(
                      _startDeviceUpload(context, ref, compatible: true),
                    );
                  },
                ),
              if (folderSupported)
                AppListTile(
                  icon: Icons.folder_copy_outlined,
                  title: '从文件夹上传',
                  subtitle: '包含子文件夹，保留目录结构',
                  onTap: () {
                    Navigator.pop(sheetContext);
                    unawaited(_startFolderUpload(context, ref));
                  },
                ),
              AppListTile(
                icon: Icons.link_rounded,
                title: '从链接下载',
                subtitle: '由 NAS 后台下载',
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

/// Target first, then files.
///
/// Picking used to happen before the target was known, which meant the device
/// copied a multi-GB video into the app sandbox (Android and iOS both do that in
/// the picker plugin) before the server could reject a read-only destination.
Future<void> _startDeviceUpload(
  BuildContext context,
  WidgetRef ref, {
  bool fromFiles = false,
  bool compatible = false,
  List<Map<String, dynamic>>? shared,
}) async {
  final target = await _resolveUploadTarget(context, ref);
  if (target == null || !context.mounted) return;

  try {
    final candidates = <UploadCandidate>[];
    if (shared != null) {
      candidates.addAll(
        shared.map(
          (row) => UploadCandidate(
            filename: '${row['name']}',
            sourcePath: '${row['uri']}',
            declaredSize: (row['size'] as num?)?.toInt() ?? 0,
          ),
        ),
      );
    } else if (Platform.isAndroid) {
      final picked = await PlatformDocumentStager().pickVideos(
        fromFiles: fromFiles,
        compatible: compatible,
      );
      if (picked == null || !context.mounted) return;
      if (picked.isEmpty) {
        showMessage(context, '没有可读取的视频，请尝试相册兼容选择或重新授权');
        return;
      }
      candidates.addAll(
        picked.map(
          (file) => UploadCandidate(
            filename: file.name,
            sourcePath: file.uri,
            declaredSize: file.sizeBytes,
          ),
        ),
      );
    } else {
      final picked = await _pickVideos(context);
      if (picked == null || picked.isEmpty || !context.mounted) return;
      candidates.addAll(picked.map(UploadCandidate.fromFile));
    }
    await ref
        .read(deviceUploadProvider.notifier)
        .enqueueCandidates(
          candidates,
          sourceId: target.sourceId,
          conflict: target.conflict,
        );
    if (!context.mounted) return;
    showMessage(
      context,
      candidates.length == 1
          ? '${candidates.first.filename} 已加入上传队列'
          : '${candidates.length} 个视频已加入上传队列',
    );
    context.push('/manage/transfers');
  } on ApiException catch (error) {
    if (context.mounted) showMessage(context, error.message, error: true);
  } on Object catch (error) {
    if (context.mounted) showMessage(context, '加入上传队列失败：$error', error: true);
  }
}

/// Imports a whole folder, preserving its sub-directories server-side.
Future<void> _startFolderUpload(BuildContext context, WidgetRef ref) async {
  final target = await _resolveUploadTarget(context, ref);
  if (target == null || !context.mounted) return;
  try {
    final result = await ref
        .read(deviceUploadProvider.notifier)
        .enqueueFolder(sourceId: target.sourceId, conflict: target.conflict);
    if (!context.mounted) return;
    if (result.cancelled) return;
    showMessage(
      context,
      result.nested > 0
          ? '已加入 ${result.total} 个视频，其中 ${result.nested} 个保留了子目录'
          : '已加入 ${result.total} 个视频',
    );
    context.push('/manage/transfers');
  } on ApiException catch (error) {
    if (context.mounted) showMessage(context, error.message, error: true);
  } on DocumentStageException catch (error) {
    if (context.mounted) showMessage(context, error.message, error: true);
  } on Object catch (error) {
    if (context.mounted) showMessage(context, '读取文件夹失败：$error', error: true);
  }
}

/// Source + conflict selection shared by the file and folder flows.
Future<_UploadTarget?> _resolveUploadTarget(
  BuildContext context,
  WidgetRef ref,
) async {
  List<Map<String, dynamic>> sources;
  try {
    sources = await ref.read(apiProvider).writableSources();
  } on ApiException catch (error) {
    if (context.mounted) showMessage(context, error.message, error: true);
    return null;
  }
  if (!context.mounted) return null;
  if (sources.isEmpty) {
    showMessage(context, '没有可写的数据源，请先在服务工作台中配置。', error: true);
    context.push('/manage/sources');
    return null;
  }
  return _chooseUploadTarget(context, sources);
}

/// Blocking notice while the platform copies the selection into the sandbox.
///
/// `FilePicker` returns only after that copy finishes, so without this the sheet
/// simply looked frozen for a large video.
Future<List<PlatformFile>?> _pickVideos(BuildContext context) async {
  var settled = false;
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        content: Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                '正在读取所选视频…\n首次选择大文件时，系统会先在本机建立一份副本，请耐心等待。',
                style: context.text.bodySmall,
              ),
            ),
          ],
        ),
      ),
    ),
  );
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
    settled = true;
    return files.isEmpty ? null : files;
  } on Object catch (error) {
    settled = true;
    if (context.mounted) showMessage(context, '无法读取所选视频：$error', error: true);
    return null;
  } finally {
    if (settled && context.mounted)
      Navigator.of(context, rootNavigator: true).pop();
    unawaited(dialog);
  }
}

class _UploadTarget {
  const _UploadTarget(this.sourceId, this.conflict);

  final String sourceId;
  final String conflict;
}

String _conflictLabel(String value) => switch (value) {
  'replace' => '替换原文件',
  'skip' => '跳过同名文件',
  _ => '自动重命名',
};

Future<_UploadTarget?> _chooseUploadTarget(
  BuildContext context,
  List<Map<String, dynamic>> sources,
) {
  var sourceId = '${sources.first['id']}';
  var conflict = 'rename';
  return showAppBottomSheet<_UploadTarget>(
    context: context,
    scrollBody: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
              child: Text('上传到', style: sheetContext.text.titleLarge),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
              child: Text(
                '先确认目标，再选择视频；大文件在本机的首次副本可能耗时较久。',
                style: sheetContext.text.bodySmall?.copyWith(
                  color: sheetContext.colors.onSurfaceVariant,
                ),
              ),
            ),
            for (final source in sources)
              AppListTile(
                icon: sourceId == '${source['id']}'
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                iconColor: sourceId == '${source['id']}'
                    ? sheetContext.colors.primary
                    : sheetContext.colors.onSurfaceVariant,
                title: '${source['name'] ?? '数据源'}',
                subtitle: '${source['kind'] ?? source['driver'] ?? ''}',
                onTap: () => setSheetState(() => sourceId = '${source['id']}'),
              ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
              child: Text('同名文件', style: sheetContext.text.titleMedium),
            ),
            for (final value in const ['rename', 'replace', 'skip'])
              AppListTile(
                icon: conflict == value
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                iconColor: conflict == value
                    ? sheetContext.colors.primary
                    : sheetContext.colors.onSurfaceVariant,
                title: _conflictLabel(value),
                onTap: () => setSheetState(() => conflict = value),
              ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => Navigator.pop(
                    sheetContext,
                    _UploadTarget(sourceId, conflict),
                  ),
                  icon: const Icon(Icons.video_library_outlined),
                  label: const Text('选择视频'),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
