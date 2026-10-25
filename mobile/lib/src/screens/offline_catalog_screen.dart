import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../models.dart';
import '../state.dart';

final cachedCatalogProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
      final api = ref.watch(apiProvider), scope = apiNamespace(ref);
      if (scope == null) return [];
      return await api.offlineCatalog?.records(scope) ?? [];
    });
String? apiNamespace(Ref ref) => ref.read(apiProvider).offlineNamespace;

class OfflineCatalogScreen extends ConsumerStatefulWidget {
  const OfflineCatalogScreen({super.key});
  @override
  ConsumerState<OfflineCatalogScreen> createState() => _OfflineCatalogState();
}

class _OfflineCatalogState extends ConsumerState<OfflineCatalogScreen> {
  String _query = '';
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('已缓存资料')),
    body: Column(
      children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('仅显示曾浏览并保存到本机的资料。未下载的视频无法离线播放；内容可能不是服务器最新状态。'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            decoration: const InputDecoration(
              labelText: '搜索本机缓存标题',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          ),
        ),
        Expanded(
          child: ref
              .watch(cachedCatalogProvider)
              .when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('无法读取缓存：$e')),
                data: (records) {
                  final rows = records
                      .where(
                        (r) => '${r['title'] ?? r['display_name']}'
                            .toLowerCase()
                            .contains(_query),
                      )
                      .toList();
                  if (rows.isEmpty)
                    return const Center(child: Text('暂无匹配的缓存资料'));
                  return ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      return ListTile(
                        leading: SizedBox(
                          width: 72,
                          height: 48,
                          child: CachedThumbnail(record: row),
                        ),
                        title: Text('${row['title'] ?? row['display_name']}'),
                        subtitle: Text(
                          '${formatDuration((row['duration_ms'] as num?)?.toInt() ?? 0)} · ${row['favorited'] == true || row['favorited'] == 1 ? '已收藏 · ' : ''}缓存资料',
                        ),
                        onTap: () => context.push(
                          '/offline/catalog/${Uri.encodeComponent('${row['id']}')}',
                        ),
                      );
                    },
                  );
                },
              ),
        ),
      ],
    ),
  );
}

class CachedThumbnail extends ConsumerWidget {
  const CachedThumbnail({super.key, required this.record});
  final Map<String, dynamic> record;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(apiProvider),
        scope = api.offlineNamespace,
        url = record['thumbnail_url']?.toString();
    if (scope == null || url == null) return const Icon(Icons.image_outlined);
    return FutureBuilder<File?>(
      future: api.offlineCatalog?.image(scope, url),
      builder: (context, snapshot) => snapshot.data != null
          ? Image.file(
              snapshot.data!,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_outlined),
            )
          : const Icon(Icons.image_outlined),
    );
  }
}

class OfflineCatalogDetailScreen extends ConsumerWidget {
  const OfflineCatalogDetailScreen({super.key, required this.videoId});
  final String videoId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.read(apiProvider), scope = api.offlineNamespace;
    return Scaffold(
      appBar: AppBar(title: const Text('缓存资料')),
      body: FutureBuilder<Map<String, dynamic>?>(
        future: scope == null
            ? Future.value()
            : api.offlineCatalog?.record(scope, videoId),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          final row = snapshot.data;
          if (row == null) return const Center(child: Text('这条资料未缓存或已被清理'));
          final tags = (row['tags'] as List?) ?? [],
              actors = (row['actors'] as List?) ?? [];
          String names(List<dynamic> values) =>
              values.map((v) => v is Map ? v['name'] ?? '' : v).join('、');
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: CachedThumbnail(record: row),
              ),
              const SizedBox(height: 16),
              Text(
                '${row['title'] ?? row['display_name']}',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                '${row['source_name'] ?? ''} · ${formatDuration((row['duration_ms'] as num?)?.toInt() ?? 0)}',
              ),
              Text(
                '缓存时间：${DateTime.fromMillisecondsSinceEpoch((row['cached_at'] as num).toInt()).toLocal()}',
              ),
              if (row['favorited'] == true || row['favorited'] == 1)
                const Text('缓存时已收藏'),
              if (tags.isNotEmpty) Text('分类：${names(tags)}'),
              if (actors.isNotEmpty) Text('人物：${names(actors)}'),
              if ('${row['description'] ?? ''}'.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text('${row['description']}'),
                ),
              if (row['index_state'] != null)
                const Text('识别状态来自上次缓存，联网后可获取最新结果。'),
              const SizedBox(height: 16),
              FutureBuilder<bool>(
                future: () async {
                  final entry = await ref
                      .read(offlineDatabaseProvider)
                      .downloadFor(videoId);
                  return entry?.status == 'completed' &&
                      entry != null &&
                      await File(entry.localPath).exists();
                }(),
                builder: (context, snapshot) => snapshot.data == true
                    ? FilledButton.icon(
                        onPressed: () => context.push(
                          '/offline/player/${Uri.encodeComponent(videoId)}',
                        ),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('播放本机下载'),
                      )
                    : const Text('未下载到本机，联网后可播放或下载。'),
              ),
            ],
          );
        },
      ),
    );
  }
}
