import '../models.dart';
import '../external_media.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../transfer_services.dart';

final offlineEntriesProvider = offlineDownloadsProvider;

/// Device files remain accessible without a server connection.
class OfflineScreen extends ConsumerWidget {
  const OfflineScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(
      title: const Text('本机离线内容'),
      actions: [
        TextButton(
          onPressed: () => context.push('/offline/catalog'),
          child: const Text('已缓存资料'),
        ),
      ],
    ),
    body: ref
        .watch(offlineEntriesProvider)
        .when(
          error: (_, _) => const Center(child: Text('无法读取本机缓存，请重新打开此页面')),
          loading: () => const Center(child: CircularProgressIndicator()),
          data: (entries) {
            final rows = entries
                .where((row) => row.status == 'completed')
                .toList();
            if (rows.isEmpty)
              return const Center(
                child: Text('暂无已下载视频', textAlign: TextAlign.center),
              );
            return ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                return ListTile(
                  leading: const Icon(Icons.offline_pin_outlined),
                  title: Text(row.title),
                  subtitle: const Text('已下载到本机'),
                  trailing: PopupMenuButton<String>(
                    tooltip: '下载文件操作',
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'external', child: Text('用其他应用打开')),
                    ],
                    onSelected: (_) => openDownloadedMedia(
                      context,
                      path: row.localPath,
                      name: row.title,
                    ),
                  ),
                  onTap: () async {
                    final exists = await File(row.localPath).exists();
                    if (!context.mounted) return;
                    if (!exists) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('缓存文件已丢失，请联网后重新下载')),
                      );
                      return;
                    }
                    context.push(
                      '/offline/player/${Uri.encodeComponent(row.videoId)}',
                      extra: PlaybackListEntry(
                        VideoRecord(
                          id: row.videoId,
                          title: row.title,
                          durationMs: 0,
                        ),
                        rows
                            .map(
                              (r) => VideoRecord(
                                id: r.videoId,
                                title: r.title,
                                durationMs: 0,
                              ),
                            )
                            .toList(),
                        origin: 'downloads',
                        localSources: {
                          for (final item in rows) item.videoId: item.localPath,
                        },
                      ),
                    );
                  },
                );
              },
            );
          },
        ),
  );
}
