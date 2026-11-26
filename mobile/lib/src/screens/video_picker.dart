import 'dart:async';
import 'package:flutter/material.dart';
import '../api.dart';
import '../models.dart';
import '../widgets.dart';

Future<List<VideoRecord>?> pickLibraryVideos(
  BuildContext context,
  ImageFindApi api, {
  bool unassignedOnly = false,
  String? collectionId,
  int maximum = 500,
  Future<void> Function(List<VideoRecord>)? onSubmit,
}) => showModalBottomSheet<List<VideoRecord>>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: false,
  builder: (context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: FractionallySizedBox(
      heightFactor: .95,
      child: _VideoPicker(
        api: api,
        unassignedOnly: unassignedOnly,
        collectionId: collectionId,
        maximum: maximum,
        onSubmit: onSubmit,
      ),
    ),
  ),
);

class _VideoPicker extends StatefulWidget {
  const _VideoPicker({
    required this.api,
    required this.unassignedOnly,
    this.collectionId,
    required this.maximum,
    this.onSubmit,
  });
  final ImageFindApi api;
  final bool unassignedOnly;
  final String? collectionId;
  final int maximum;
  final Future<void> Function(List<VideoRecord>)? onSubmit;
  @override
  State<_VideoPicker> createState() => _VideoPickerState();
}

class _VideoPickerState extends State<_VideoPicker> {
  final _search = TextEditingController();
  final _listScroll = ScrollController();
  final _selected = <String, VideoRecord>{};
  final _rows = <VideoRecord>[];
  Timer? _debounce;
  int _generation = 0;
  bool _busy = false, _more = true, _saving = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _generation++;
    _debounce?.cancel();
    _search.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  void _showError(String message) {
    setState(() => _error = message);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _listScroll.hasClients) _listScroll.jumpTo(0);
    });
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_busy || !_more)) return;
    final generation = reset ? ++_generation : _generation;
    if (reset) _rows.clear();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await widget.api.getList(
        widget.collectionId == null
            ? 'media'
            : 'collections/${widget.collectionId}/unassigned-videos',
        query: {
          'unassigned_only': widget.unassignedOnly,
          'q': _search.text.trim(),
          'limit': 24,
          'offset': _rows.length,
          'sort': 'added',
          'media_type': 'all',
        },
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _rows.addAll(rows.map(VideoRecord.fromJson));
        _more = rows.length == 24;
      });
    } catch (error) {
      if (mounted && generation == _generation) _showError('$error');
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (MediaQuery.viewInsetsOf(context).bottom == 0)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.unassignedOnly ? '添加未归属媒体' : '选择媒体',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: TextField(
          controller: _search,
          decoration: InputDecoration(
            suffixIcon: MediaQuery.viewInsetsOf(context).bottom > 0
                ? IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  )
                : null,
            prefixIcon: const Icon(Icons.search),
            hintText: '搜索图片或视频',
          ),
          onChanged: (_) {
            _debounce?.cancel();
            _generation++;
            _debounce = Timer(
              const Duration(milliseconds: 300),
              () => _load(reset: true),
            );
          },
        ),
      ),
      if (widget.unassignedOnly)
        const Padding(
          padding: EdgeInsets.all(8),
          child: Text('仅显示尚未加入任何合集的媒体'),
        ),
      Expanded(
        child: ListView.builder(
          controller: _listScroll,
          itemCount: _rows.length + 1 + (_error != null ? 1 : 0),
          itemBuilder: (context, index) {
            if (_error != null) {
              if (index == 0)
                return ListTile(
                  title: Text(_error!),
                  trailing: TextButton(
                    onPressed: () => _load(reset: _rows.isEmpty),
                    child: const Text('重试'),
                  ),
                );
              index--;
            }
            if (index == _rows.length) {
              if (_busy)
                return const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: CircularProgressIndicator()),
                );
              if (_more)
                return TextButton(onPressed: _load, child: const Text('加载更多'));
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: Text(_rows.isEmpty ? '没有符合条件的媒体' : '已显示全部'),
                ),
              );
            }
            final row = _rows[index],
                selected = _selected.containsKey(_rows[index].id);
            return CheckboxListTile(
              key: ValueKey(row.id),
              secondary: SizedBox(
                width: 96,
                height: 60,
                child: MediaCover(
                  api: widget.api,
                  url: row.thumbnailUrl,
                  fit: BoxFit.contain,
                ),
              ),
              title: Text(
                row.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(formatDuration(row.durationMs)),
              value: selected,
              onChanged: !selected && _selected.length >= widget.maximum
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _selected[row.id] = row;
                      } else {
                        _selected.remove(row.id);
                      }
                    }),
            );
          },
        ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _selected.isEmpty || _saving
                  ? null
                  : () async {
                      final values = _selected.values.toList();
                      if (widget.onSubmit == null) {
                        Navigator.pop(context, values);
                        return;
                      }
                      setState(() {
                        _saving = true;
                        _error = null;
                      });
                      try {
                        await widget.onSubmit!(values);
                        if (context.mounted) Navigator.pop(context, values);
                      } catch (error) {
                        if (mounted) _showError('$error');
                      } finally {
                        if (mounted) setState(() => _saving = false);
                      }
                    },
              child: Text(_saving ? '正在添加…' : '确定（${_selected.length}）'),
            ),
          ),
        ),
      ),
    ],
  );
}

Future<void> addUnassignedVideos(
  BuildContext context,
  ImageFindApi api,
  String collectionId, {
  String? parentId,
}) async {
  final selection = await pickLibraryVideos(
    context,
    api,
    unassignedOnly: true,
    collectionId: collectionId,
    onSubmit: (selection) async {
      await api.postMap(
        'collections/$collectionId/videos',
        data: {
          'video_ids': selection.map((v) => v.id).toList(),
          'append': true,
          'unassigned_only': true,
          'parent_id': parentId,
        },
      );
      api.catalogMemory.invalidate(
        (key) =>
            key.startsWith('collections') ||
            key.startsWith('videos') ||
            key.startsWith('video-page:') ||
            key.startsWith('home'),
      );
    },
  );
  if (selection != null && context.mounted)
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已添加 ${selection.length} 项媒体')));
}
