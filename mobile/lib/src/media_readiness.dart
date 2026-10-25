import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'state.dart';

/// Confirm each capability from the media record; upload progress is separate.
class MediaReadiness extends ConsumerStatefulWidget {
  const MediaReadiness({super.key, required this.videoId, this.onTasks});
  final String? videoId;
  final VoidCallback? onTasks;
  @override
  ConsumerState<MediaReadiness> createState() => _MediaReadinessState();
}

class _MediaReadinessState extends ConsumerState<MediaReadiness> {
  Future<Map<String, dynamic>>? _request;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final id = widget.videoId;
    _request = id == null || id.isEmpty
        ? null
        : ref.read(apiProvider).getMap('videos/${Uri.encodeComponent(id)}');
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _status(context),
      if (widget.onTasks != null)
        TextButton(onPressed: widget.onTasks, child: const Text('查看处理任务')),
    ],
  );

  Widget _status(BuildContext context) {
    if (_request == null)
      return const ListTile(
        title: Text('媒体关联正在确认'),
        subtitle: Text('传输与入库、AI 检索分别处理，请稍后查看任务进度。'),
      );
    return FutureBuilder<Map<String, dynamic>>(
      future: _request,
      builder: (context, snapshot) {
        if (snapshot.hasError)
          return ListTile(
            title: const Text('暂时无法确认媒体状态'),
            subtitle: Text('${snapshot.error}'),
            trailing: TextButton(
              onPressed: () => setState(_reload),
              child: const Text('重试'),
            ),
          );
        if (!snapshot.hasData) return const ListTile(title: Text('正在确认媒体状态…'));
        final data = snapshot.data!;
        final index = data['index_state'] is Map
            ? data['index_state'] as Map
            : const {};
        const labels = {
          'ready': '已就绪',
          'pending': '待处理',
          'failed': '处理失败',
          'outdated': '待更新',
          'unavailable': '当前不可用',
        };
        return ListTile(
          title: const Text('媒体处理状态'),
          subtitle: Text(
            [
              '播放入口：${data['available'] == true || data['available'] == 1 ? '可用' : '暂不可用'}',
              for (final capability in {
                'visual': 'AI 画面检索',
                'ocr': '画面文字检索',
                'faces': '人物检索',
              }.entries)
                '${capability.value}：${labels[index[capability.key]] ?? '正在确认'}',
              '传输完成不表示 AI 检索已就绪。',
            ].join('\n'),
          ),
        );
      },
    );
  }
}
