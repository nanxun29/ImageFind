import 'overlay_sheet.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api.dart';
import 'models.dart';
import 'offline_actions.dart';
import 'state.dart';
import 'theme.dart';
import 'transfer_services.dart';
import 'widgets.dart';
import 'screens/video_organize.dart';

void refreshVideoSurfaces(WidgetRef ref) {
  ref
      .read(apiProvider)
      .catalogMemory
      .invalidate((key) => !key.startsWith('preferences?'));
  ref.read(eventRevisionProvider.notifier).state++;
  ref.invalidate(homeProvider);
  ref.invalidate(videosProvider);
  ref.invalidate(collectionsProvider);
  ref.invalidate(peopleProvider);
}

Future<void> showVideoActions(
  BuildContext context,
  WidgetRef ref,
  VideoRecord video,
) async {
  final offline = await ref.read(offlineDatabaseProvider).downloadFor(video.id);
  final hasOfflineFile =
      offline?.status == 'completed' &&
      offline != null &&
      await File(offline.localPath).exists();
  final isDownloading = ref
      .read(offlineDownloadControllerProvider)
      .contains(video.id);
  if (!context.mounted) return;

  final action = await showAppBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheetContext) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: sheetContext.text.titleLarge,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    video.sourceName.isEmpty
                        ? (video.isImage ? '图片操作' : '视频操作')
                        : video.sourceName,
                    style: sheetContext.text.bodySmall?.copyWith(
                      color: sheetContext.colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            GroupSurface(
              children: [
                AppListTile(
                  icon: video.progressMs > 0
                      ? Icons.play_circle_outline_rounded
                      : Icons.play_arrow_rounded,
                  title: video.isImage
                      ? '查看图片'
                      : video.progressMs > 0
                      ? '从上次进度继续'
                      : '播放',
                  subtitle: !video.isImage && video.progressMs > 0
                      ? '从 ${formatDuration(video.progressMs)} 开始'
                      : null,
                  onTap: () => Navigator.pop(sheetContext, 'play'),
                ),
                AppListTile(
                  icon: video.favorited
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  title: video.favorited ? '取消收藏' : '收藏',
                  onTap: () => Navigator.pop(sheetContext, 'favorite'),
                ),
                AppListTile(
                  icon: Icons.sell_outlined,
                  title: '加入分类',
                  onTap: () => Navigator.pop(sheetContext, 'add_tags'),
                ),
                AppListTile(
                  icon: Icons.collections_bookmark_outlined,
                  title: '加入合集',
                  onTap: () => Navigator.pop(sheetContext, 'add_collection'),
                ),
                if (isDownloading)
                  AppListTile(
                    icon: Icons.downloading_rounded,
                    title: '正在下载',
                    subtitle: '前往传输中心查看进度',
                    onTap: () => Navigator.pop(sheetContext, 'view_transfer'),
                  )
                else if (hasOfflineFile && !video.isImage)
                  AppListTile(
                    icon: Icons.offline_bolt_rounded,
                    title: '播放离线视频',
                    subtitle: '直接读取本机缓存',
                    onTap: () => Navigator.pop(sheetContext, 'play_offline'),
                  )
                else
                  AppListTile(
                    icon: Icons.download_for_offline_outlined,
                    title: offline == null ? '创建离线缓存' : '重试离线下载',
                    subtitle: '优先使用云盘直连',
                    onTap: () => Navigator.pop(sheetContext, 'download'),
                  ),
                if (offline != null && !isDownloading)
                  AppListTile(
                    icon: Icons.delete_sweep_outlined,
                    title: '删除本机缓存',
                    subtitle: '不会删除服务器源文件',
                    onTap: () => Navigator.pop(sheetContext, 'delete_cache'),
                  ),
                AppListTile(
                  icon: Icons.info_outline_rounded,
                  title: '查看视频详情',
                  onTap: () => Navigator.pop(sheetContext, 'detail'),
                ),
                AppListTile(
                  icon: Icons.delete_outline_rounded,
                  iconColor: sheetContext.colors.error,
                  title: '删除源文件',
                  subtitle: '文件将移入服务器回收站，本机缓存会保留',
                  onTap: () => Navigator.pop(sheetContext, 'delete_source'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted) return;

  switch (action) {
    case 'play':
      context.push('/player/${video.id}?t=${video.progressMs}', extra: video);
      break;
    case 'play_offline':
    case 'detail':
      context.push('/player/${video.id}', extra: video);
      break;
    case 'add_tags':
    case 'add_collection':
      if (await organizeVideo(
        context,
        ref.read(apiProvider),
        video,
        collection: action == 'add_collection',
      )) {
        refreshVideoSurfaces(ref);
        if (context.mounted) showMessage(context, '整理已完成');
      }
      break;
    case 'favorite':
      try {
        await ref.read(apiProvider).updateVideoState(video.id, {
          'favorited': !video.favorited,
        });
        refreshVideoSurfaces(ref);
        if (context.mounted) {
          showMessage(context, video.favorited ? '已取消收藏' : '已收藏');
        }
      } on ApiException catch (error) {
        if (context.mounted) showMessage(context, error.message, error: true);
      }
      break;
    case 'download':
      await downloadOfflineWithFallback(context, ref, video);
      break;
    case 'view_transfer':
      context.push('/manage/transfers');
      break;
    case 'delete_cache':
      try {
        await ref
            .read(offlineDownloadControllerProvider.notifier)
            .remove(video.id);
        if (context.mounted) showMessage(context, '本机缓存已删除');
      } on ApiException catch (error) {
        if (context.mounted) showMessage(context, error.message, error: true);
      }
      break;
    case 'delete_source':
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          title: const Text('删除服务器源文件？'),
          content: Text('“${video.title}”将移入服务器回收站。已有的本机离线缓存不会删除。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: dialogContext.colors.error,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('删除源文件'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
      try {
        await ref.read(apiProvider).delete('videos/${video.id}');
        refreshVideoSurfaces(ref);
        if (context.mounted) showMessage(context, '源文件已移入服务器回收站');
      } on ApiException catch (error) {
        if (context.mounted) showMessage(context, error.message, error: true);
      }
      break;
  }
}
