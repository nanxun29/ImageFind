import '../media_deletion_dialog.dart';
import '../catalog_view.dart';
import 'shell.dart' show uploadIntoPage, showLibraryUploadSheet;
import '../collection_sort.dart';
import 'collection_browser.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../transfer_awake.dart';
import '../overlay_sheet.dart';
import 'tag_ai.dart';
import 'person_management.dart';
import '../scroll_to_top.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../recent_searches.dart';
import '../bulk_cover.dart';
import 'catalog_actions.dart';
import 'search_image_crop.dart';
import '../models.dart';
import '../paged_catalog.dart';
import '../state.dart';
import '../theme.dart';
import '../video_actions.dart';
import '../widgets.dart';

class AccountAvatar extends ConsumerWidget {
  const AccountAvatar({super.key, this.size = 18});
  final double size;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider).asData?.value;
    final avatar = profile?['avatar'];
    final text = avatar is Map ? '${avatar['text'] ?? ''}'.trim() : '';
    if (text.isEmpty)
      return Icon(Icons.person_outline, color: Colors.white, size: size + 6);
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Colors.white,
        fontSize: size,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _playQueues = <String, List<VideoRecord>>{};
  int selected = 0;
  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    final active = selected;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 62,
        titleSpacing: 6,
        title: Row(
          children: [
            if (MediaQuery.sizeOf(context).width < 600)
              Semantics(
                button: true,
                label: '我的',
                child: InkWell(
                  onTap: () => context.go('/profile'),
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    width: context.minTouch,
                    height: context.minTouch,
                    decoration: BoxDecoration(
                      color: context.colors.primary,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    alignment: Alignment.center,
                    child: const AccountAvatar(),
                  ),
                ),
              ),
            if (MediaQuery.sizeOf(context).width < 600)
              const SizedBox(width: 9),
            Expanded(
              child: InkWell(
                onTap: () => context.go('/search'),
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  height: context.minTouch,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: context.colors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 21,
                        color: context.colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '搜画面、字幕或人物',
                          overflow: TextOverflow.ellipsis,
                          style: context.text.bodySmall?.copyWith(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 3),
            IconButton(
              onPressed: () => context.push('/manage/activity'),
              tooltip: '资料库活动',
              icon: const Icon(Icons.notifications_none_rounded),
            ),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(46),
          child: _HomeChannels(
            selected: selected,
            onSelected: (value) {
              setState(() => selected = value);
            },
          ),
        ),
      ),
      body: IndexedStack(
        index: active,
        children: [
          for (final entry in [
            'recommended',
            'latest',
            'unorganized',
          ].asMap().entries)
            PagedCatalog<VideoRecord>(
              key: ValueKey('${api.serverRoot}:${entry.value}'),
              active: active == entry.key,
              memory: api.catalogMemory,
              cacheKey: 'feed:${entry.value}',
              toolbar: (context, items) {
                _playQueues[entry.value] = items;
                return const SizedBox.shrink();
              },
              load: (cursor) => api.homePage(entry.value, cursor: cursor),
              identity: (video) => video.id,
              emptyTitle: entry.value == 'unorganized' ? '没有待整理的视频' : '暂无视频',
              itemBuilder: (context, video, index) => MediaCard(
                video: video,
                api: api,
                treatment: index % 2,
                onTap: () => context.push(
                  '/player/${video.id}',
                  extra: PlaybackListEntry(
                    video,
                    _playQueues[entry.value] ?? [video],
                  ),
                ),
                onLongPress: () => showVideoActions(context, ref, video),
              ),
            ),
        ],
      ),
    );
  }
}

class _HomeChannels extends StatelessWidget {
  const _HomeChannels({required this.onSelected, required this.selected});
  final int selected;
  final ValueChanged<int> onSelected;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 46,
    child: Row(
      children: ['推荐', '最新', '待整理'].asMap().entries.map((entry) {
        final active = selected == entry.key;
        return Expanded(
          child: InkWell(
            onTap: () {
              onSelected(entry.key);
            },
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: active ? context.colors.primary : Colors.transparent,
                    width: 2,
                  ),
                ),
              ),
              child: Text(
                entry.value,
                style: context.text.bodySmall?.copyWith(
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active
                      ? context.colors.onSurface
                      : context.colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    ),
  );
}

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.taskId});
  final String? taskId;
  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _query = TextEditingController();
  bool _loading = false;
  bool _searched = false;
  String? _error;
  String _submittedText = '', _resultLabel = '';
  String? _submittedImagePath, _submittedImageId;
  Uint8List? _submittedImagePng;
  List<SearchHit> _hits = const [];
  String _type = 'all';
  int _searchSequence = 0;
  String? _pendingTask;
  String? _resultTask;
  int? _nextCursor;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _openRequestedTask();
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.taskId != widget.taskId) _openRequestedTask();
  }

  void _openRequestedTask() {
    final id = widget.taskId;
    if (id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && id == widget.taskId) unawaited(_showTask(id));
    });
  }

  @override
  void dispose() {
    _searchSequence++;
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    ref.listen(recentSearchesProvider, (_, next) {
      final taskId = _pendingTask;
      if (taskId == null) return;
      for (final task in next.asData?.value ?? <Map<String, dynamic>>[]) {
        if (task['id'] != taskId || searchTaskActive(task)) continue;
        if (task['status'] == 'completed') {
          unawaited(_showTask(taskId, label: task['label'] as String?));
        } else {
          setState(() {
            _pendingTask = null;
            _loading = false;
            if (task['status'] == 'failed') _error = '搜索失败，请重试';
          });
        }
        break;
      }
    });
    final filtered = _type == 'all'
        ? _hits
        : _hits
              .where(
                (hit) => _type == 'images'
                    ? hit.video.isImage
                    : _type == 'videos'
                    ? !hit.video.isImage && hit.positionMs == 0
                    : hit.kind == _type,
              )
              .toList();
    final searchPane = Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _query,
                    autofocus: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: '搜视频、字幕或画面',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: IconButton(
                        onPressed: _pickImage,
                        tooltip: '以图搜图',
                        icon: const Icon(Icons.image_search_outlined),
                      ),
                    ),
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 4),
                TextButton(onPressed: _search, child: const Text('搜索')),
                IconButton(
                  onPressed: () => showRecentSearches(context),
                  tooltip: '近期搜索',
                  icon: const Icon(Icons.history),
                ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            children: [
              for (final item in const [
                ('all', '综合'),
                ('videos', '视频'),
                ('images', '图片'),
                ('visual', '画面'),
                ('ocr', '文字'),
                ('person', '人物'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(item.$2),
                    selected: _type == item.$1,
                    onSelected: (_) => setState(() => _type = item.$1),
                  ),
                ),
            ],
          ),
        ),

        if (_hits.isNotEmpty && (_loading || _error != null))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              children: [
                if (_loading) const LinearProgressIndicator(),
                Text(
                  '${_loading ? '正在更新，当前显示' : '当前显示'}：$_resultLabel',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_error != null) _searchFailure(),
              ],
            ),
          ),
        Expanded(
          child: _loading && _hits.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _hits.isEmpty
              ? EmptyState(
                  icon: Icons.search_off_rounded,
                  title: '搜索没有完成',
                  message: '',
                  action: _searchFailure(),
                )
              : !_searched
              ? const EmptyState(
                  icon: Icons.manage_search_rounded,
                  title: '搜索视频',
                )
              : filtered.isEmpty
              ? const EmptyState(
                  icon: Icons.search_off_rounded,
                  title: '没有找到相关内容',
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 22),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => _SearchHitCard(
                    hit: filtered[index],
                    api: api,
                    onLongPress: () =>
                        showVideoActions(context, ref, filtered[index].video),
                  ),
                ),
        ),
        if (_nextCursor != null && !_loading)
          TextButton(
            onPressed: _loadingMore ? null : _loadMore,
            child: const Text('加载更多'),
          ),
      ],
    );
    if (MediaQuery.sizeOf(context).width < 840 || filtered.isEmpty)
      return ScrollToTopRegion(child: Scaffold(body: searchPane));
    return Scaffold(
      body: Row(
        children: [
          SizedBox(width: 470, child: searchPane),
          VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
          Expanded(
            child: _SearchPreview(hit: filtered.first, api: api),
          ),
        ],
      ),
    );
  }

  Widget _searchFailure() => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    children: [
      Text(_error == '图片已不可用，请重新选择' ? '请重新选择图片' : '搜索失败'),
      TextButton(
        onPressed: _error == '图片已不可用，请重新选择' ? _pickImage : _retrySearch,
        child: Text(_error == '图片已不可用，请重新选择' ? '选择图片' : '重试'),
      ),
      TextButton(
        onPressed: () => showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            title: const Text('错误详情'),

            content: SelectableText(_error ?? ''),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
        child: const Text('详情'),
      ),
    ],
  );

  Future<void> _retrySearch() async {
    if (_resultTask case final id?) {
      await _showTask(id);
    } else if (_submittedImagePath != null && _submittedImageId == null) {
      await _uploadSearchImage(_submittedImagePath!, _submittedText);
    } else {
      await _search(
        imageId: _submittedImageId,
        text: _submittedText,
        retry: true,
      );
    }
  }

  Future<void> _search({
    String? imageId,
    int? sequence,
    String? text,
    bool retry = false,
  }) async {
    FocusScope.of(context).unfocus();
    final query = text ?? _query.text.trim();
    if (query.isEmpty && imageId == null) return;
    if (!retry && sequence == null) {
      _submittedText = query;
      _submittedImagePath = null;
      _submittedImagePng = null;
      _submittedImageId = imageId;
    }
    final ticket = sequence ?? ++_searchSequence;
    if (ticket != _searchSequence || !mounted) return;
    setState(() {
      _loading = true;
      _pendingTask = null;
      _resultTask = null;
      _nextCursor = null;
      _error = null;
    });
    try {
      final api = ref.read(apiProvider);
      final recent = ref.read(recentSearchesProvider.notifier);
      final task = await api.postMap(
        'search-tasks',
        data: {
          'text': query.isEmpty ? null : query,
          'image_id': imageId,
          'media_type': 'all',
        },
      );
      final id = task['id'] as String;
      if (mounted && ticket == _searchSequence) {
        setState(() => _pendingTask = id);
      }
      recent.submitted(id, imageId == null ? query : '图片搜索');
      await recent.refresh();
    } catch (error) {
      if (mounted && ticket == _searchSequence)
        setState(() {
          _error = error is ApiException ? error.message : '搜索失败，请重试';
          _loading = false;
          _searched = true;
        });
    }
  }

  Future<void> _showTask(String id, {String? label}) async {
    final api = ref.read(apiProvider);
    final ticket = ++_searchSequence;
    setState(() {
      _pendingTask = null;
      _resultTask = id;
      _nextCursor = null;
      _loading = true;
      _error = null;
    });
    try {
      label ??= (await api.getMap('search-tasks/$id'))['label'] as String?;
      final page = await api.getMap('search-tasks/$id/results');
      if (!mounted || ticket != _searchSequence) return;
      setState(() {
        _resultLabel = label ?? '';
        _hits = asJsonList(page['items']).map(SearchHit.fromJson).toList();
        _nextCursor = page['next_cursor'] as int?;
        _searched = true;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || ticket != _searchSequence) return;
      setState(() {
        _error = error is ApiException ? error.message : '无法读取搜索结果';
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final id = _resultTask;
    final cursor = _nextCursor;
    if (id == null || cursor == null || _loadingMore) return;
    final ticket = _searchSequence;
    setState(() => _loadingMore = true);
    try {
      final page = await ref
          .read(apiProvider)
          .getMap('search-tasks/$id/results', query: {'cursor': cursor});
      if (!mounted || ticket != _searchSequence) return;
      setState(() {
        _hits = [
          ..._hits,
          ...asJsonList(page['items']).map(SearchHit.fromJson),
        ];
        _nextCursor = page['next_cursor'] as int?;
      });
    } catch (_) {
      if (mounted && ticket == _searchSequence)
        showMessage(context, '加载更多结果失败，请重试');
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _pickImage() async {
    final source = await showAppBottomSheet<ImageSource>(
      context: context,
      scrollBody: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppListTile(
                icon: Icons.photo_library_outlined,
                title: '从照片中选择',
                onTap: () => Navigator.pop(context, ImageSource.gallery),
              ),
              AppListTile(
                icon: Icons.camera_alt_outlined,
                title: '拍摄一张照片',
                onTap: () => Navigator.pop(context, ImageSource.camera),
              ),
            ],
          ),
        ),
      ),
    );
    if (source == null) return;
    XFile? image;
    try {
      image = await ImagePicker().pickImage(source: source);
    } catch (_) {
      if (mounted) showMessage(context, '无法打开相机或相册，请检查权限后重试', error: true);
      return;
    }
    if (image == null || !mounted) return;
    final selection = await Navigator.of(context, rootNavigator: true)
        .push<SearchImageSelection>(
          MaterialPageRoute(builder: (_) => SearchImageCrop(file: image!)),
        );
    if (selection == null || !mounted) return;
    _submittedText = _query.text.trim();
    _submittedImagePath = image.path;
    _submittedImagePng = selection.png;
    _submittedImageId = null;
    await _uploadSearchImage(image.path, _submittedText);
  }

  Future<void> _uploadSearchImage(String path, String query) async {
    final ticket = ++_searchSequence;
    setState(() {
      _resultTask = null;
      _loading = true;
      _error = null;
    });
    try {
      final png = _submittedImagePng;
      if (png == null && !File(path).existsSync()) {
        throw const ApiException('图片已不可用，请重新选择');
      }
      if (!mounted || ticket != _searchSequence) return;
      final api = ref.read(apiProvider);
      final imageId = png == null
          ? await api.uploadQueryImage(path)
          : await api.uploadQueryImagePng(png);
      if (!mounted || ticket != _searchSequence) return;
      _submittedImageId = imageId;
      _submittedImagePng = null;
      await _search(imageId: imageId, sequence: ticket, text: query);
    } catch (error) {
      if (!mounted || ticket != _searchSequence) return;
      setState(() {
        _loading = false;
        _searched = true;
        _error = error is ApiException ? error.message : '图片搜索失败，请重试';
      });
    }
  }
}

void _playSearchHit(BuildContext context, SearchHit hit) {
  final id = hit.video.id.trim();
  if (id.isEmpty) {
    showMessage(context, '这条搜索结果缺少影片编号，无法播放', error: true);
    return;
  }
  context.push(
    '/player/${Uri.encodeComponent(id)}?t=${hit.positionMs}',
    extra: hit.video,
  );
}

class _SearchHitCard extends StatelessWidget {
  const _SearchHitCard({
    required this.hit,
    required this.api,
    required this.onLongPress,
  });
  final SearchHit hit;
  final ImageFindApi api;
  final VoidCallback onLongPress;
  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onLongPress: onLongPress,
      onTap: () => _playSearchHit(context, hit),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 142,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: MediaCover(
                  api: api,
                  url: hit.thumbnailUrl,
                  treatment: hit.video.id.hashCode.isEven ? 0 : 1,
                  duration: hit.video.isImage
                      ? null
                      : formatDuration(hit.positionMs),
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hit.video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 7),
                  if (hit.evidence.isNotEmpty)
                    Text(
                      '“${hit.evidence}”',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 15,
                        color: context.colors.primary,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          _kindLabel(hit.kind),
                          style: context.text.bodySmall?.copyWith(
                            color: context.colors.primary,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, size: 19),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SearchPreview extends StatelessWidget {
  const _SearchPreview({required this.hit, required this.api});
  final SearchHit hit;
  final ImageFindApi api;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: MediaCover(
                  api: api,
                  url: hit.thumbnailUrl,
                  treatment: 0,
                  duration: hit.video.isImage
                      ? null
                      : formatDuration(hit.positionMs),
                  borderRadius: 18,
                ),
              ),
              const SizedBox(height: 22),
              Text(hit.video.title, style: context.text.headlineMedium),
              if (hit.evidence.isNotEmpty) ...[
                const SizedBox(height: 9),
                Text(
                  '“${hit.evidence}”',
                  style: context.text.bodyLarge?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => _playSearchHit(context, hit),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(
                  hit.video.isImage
                      ? '查看图片'
                      : '从 ${formatDuration(hit.positionMs)} 播放',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

String _kindLabel(String kind) => switch (kind) {
  'visual' => '画面语义',
  'subtitle' => '字幕',
  'ocr' => '画面文字',
  'person' => '人物',
  _ => '标题与资料',
};

class FavoritesScreen extends ConsumerWidget {
  const FavoritesScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: const Text('我的收藏')),
    body: _VideoCatalog(
      api: ref.watch(apiProvider),
      emptyTitle: '还没有收藏的媒体',
      showMenu: false,
      query: const {'favorite': true, 'sort': 'favorited'},
    ),
  );
}

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, this.initialTab});
  final String? initialTab;
  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  late String tab = _libraryTab(widget.initialTab);
  final _videoCatalog = GlobalKey<_VideoCatalogState>();

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != null &&
        widget.initialTab != oldWidget.initialTab) {
      setState(() => tab = _libraryTab(widget.initialTab));
    }
  }

  String _libraryTab(String? value) =>
      {'videos', 'collections', 'series', 'people', 'tags'}.contains(value)
      ? value!
      : 'videos';
  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    final Widget body = switch (tab) {
      'collections' => CatalogListPane<List<CollectionRecord>>(
        api: api,
        path: 'collections',
        load: (force) => api.collections(force: force),
        data: (items) => items.isEmpty
            ? const EmptyState(
                icon: Icons.collections_bookmark_outlined,
                title: '还没有合集',
              )
            : _CollectionGrid(items: items, api: api),
      ),
      'people' => PagedCatalog<PersonRecord>(
        key: ValueKey('${api.serverRoot}:people'),
        memory: api.catalogMemory,
        cacheKey: 'people-page',
        load: (cursor) => api.peoplePage(cursor: cursor),
        identity: (person) => person.id,
        people: true,
        emptyTitle: '还没有识别到人物',
        itemBuilder: (context, person, index) => InkWell(
          onTap: () => context.push('/person/${person.id}', extra: person),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: MediaCover(
                  api: api,
                  url: person.thumbnailUrl,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                person.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodyMedium,
              ),
              Text(
                '${person.faceCount} 张人脸',
                maxLines: 1,
                style: context.text.bodySmall,
              ),
            ],
          ),
        ),
      ),
      'series' => _GenericApiList(path: 'series', emptyTitle: '还没有系列'),
      'tags' => const TagBrowseList(),
      _ => _VideoCatalog(
        key: _videoCatalog,
        showMenu: false,
        api: api,
        emptyTitle: '资料库还是空的',
      ),
    };
    return ScrollToTopRegion(
      child: Scaffold(
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 6, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('资料库', style: context.text.headlineMedium),
                    ),
                    IconButton(
                      tooltip: '上传',
                      icon: const Icon(Icons.upload_outlined),
                      onPressed: () => showLibraryUploadSheet(context, ref),
                    ),
                    IconButton(
                      onPressed: () async {
                        if (tab == 'videos') {
                          await _videoCatalog.currentState?.showActions();
                          return;
                        }
                        final action = await showAppBottomSheet<String>(
                          context: context,
                          scrollBody: true,
                          builder: (sheet) => SafeArea(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ListTile(
                                  leading: const Icon(Icons.refresh),
                                  title: const Text('刷新'),
                                  onTap: () => Navigator.pop(sheet, 'refresh'),
                                ),
                                if (tab == 'collections')
                                  ListTile(
                                    leading: const Icon(Icons.add),
                                    title: const Text('新建合集'),
                                    onTap: () => Navigator.pop(sheet, 'create'),
                                  ),
                              ],
                            ),
                          ),
                        );
                        if (!context.mounted || action == null) return;
                        if (action == 'create') {
                          await createLibraryCollection(context, api);
                          return;
                        }
                        api.catalogMemory.invalidate(
                          (key) => !key.startsWith('preferences?'),
                        );
                        try {
                          if (tab != 'people')
                            await api.catalogList(
                              tab == 'tags' ? 'tag-groups' : tab,
                              force: true,
                            );
                        } catch (error) {
                          if (context.mounted)
                            showMessage(
                              context,
                              '更新失败，已保留当前内容：$error',
                              error: true,
                            );
                        }
                      },
                      tooltip: '资料库菜单',
                      icon: const Icon(Icons.more_horiz_rounded),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 5,
                  ),
                  children: [
                    for (final item in const [
                      ('videos', '媒体'),
                      ('collections', '合集'),
                      ('series', '系列'),
                      ('people', '人物'),
                      ('tags', '标签'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(item.$2),
                          selected: tab == item.$1,
                          onSelected: (_) {
                            setState(() => tab = item.$1);
                            if (item.$1 == 'videos')
                              ref.invalidate(videosProvider);
                            if (item.$1 == 'collections')
                              ref.invalidate(collectionsProvider);
                          },
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: (tab == 'people' || tab == 'videos')
                    ? body
                    : RefreshIndicator(
                        onRefresh: () async {
                          final path = tab == 'tags' ? 'tag-groups' : tab;
                          final api = ref.read(apiProvider);
                          await api.catalogList(path, force: true).catchError((
                            Object error,
                          ) {
                            if (context.mounted)
                              showMessage(context, '更新失败，已保留当前内容', error: true);
                            return <Map<String, dynamic>>[];
                          });
                          if (tab == 'videos') ref.invalidate(videosProvider);
                          if (tab == 'collections')
                            ref.invalidate(collectionsProvider);
                        },
                        child: SingleChildScrollView(
                          key: PageStorageKey('library:$tab'),
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(
                            MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                            7,
                            MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                            24,
                          ),
                          child: body,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final profile = ref.watch(profileProvider).asData?.value;
    return ScrollToTopRegion(
      child: Scaffold(
        body: SafeArea(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              14,
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              28,
            ),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  children: [
                    Container(
                      width: 66,
                      height: 66,
                      decoration: BoxDecoration(
                        color: context.colors.primary,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      alignment: Alignment.center,
                      child: const AccountAvatar(size: 22),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${profile?['nickname'] ?? '管理员'}',
                            style: context.text.titleLarge,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '仅私人可见',
                            style: context.text.bodySmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: const BoxDecoration(
                                  color: AppColors.success,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  ref.watch(apiProvider).serverRoot ??
                                      'ImageFind',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.text.bodySmall?.copyWith(
                                    color: context.colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => showRecentSearches(context),
                      tooltip: '近期搜索',
                      icon: const Icon(Icons.manage_search),
                    ),
                    IconButton(
                      onPressed: () => _themeSheet(context, ref, themeMode),
                      tooltip: '外观设置',
                      icon: const Icon(Icons.settings_outlined),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: _ProfileShortcut(
                      icon: Icons.history_rounded,
                      label: '观看历史',
                      onTap: () => context.push('/manage/history'),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: _ProfileShortcut(
                      icon: Icons.star_outline_rounded,
                      label: '我的收藏',
                      onTap: () => context.push('/favorites'),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: _ProfileShortcut(
                      icon: Icons.swap_vert_rounded,
                      label: '传输任务',
                      onTap: () => context.push('/manage/transfers'),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: _ProfileShortcut(
                      icon: Icons.download_for_offline_outlined,
                      label: '离线内容',
                      onTap: () => context.push('/offline'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Material(
                color: context.colors.primaryContainer,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => context.push('/workbench'),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: context.colors.primary,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            Icons.build_outlined,
                            color: context.colors.onPrimary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('服务工作台', style: context.text.titleMedium),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded),
                      ],
                    ),
                  ),
                ),
              ),
              const SectionHeading(title: '播放与外观'),
              GroupSurface(
                children: [
                  AppListTile(
                    icon: Icons.visibility_off_outlined,
                    title: '隐私遮罩',
                    subtitle: '浏览时模糊所有封面',
                    trailing: Switch.adaptive(
                      value: ref.watch(maskCoversProvider).valueOrNull ?? false,
                      onChanged: (value) async {
                        try {
                          await ref.read(apiProvider).updatePreferences({
                            'mask_covers': value,
                          });
                          ref.invalidate(maskCoversProvider);
                        } catch (error) {
                          if (context.mounted)
                            showMessage(context, '$error', error: true);
                        }
                      },
                    ),
                  ),
                  AppListTile(
                    icon: Icons.dark_mode_outlined,
                    title: '外观',
                    subtitle: switch (themeMode) {
                      ThemeMode.dark => '深色',
                      ThemeMode.light => '浅色',
                      _ => '跟随系统',
                    },
                    onTap: () => _themeSheet(context, ref, themeMode),
                  ),
                ],
              ),
              const GroupSurface(children: [TransferAwakeTile()]),
              const SectionHeading(title: '账户与服务'),
              GroupSurface(
                children: [
                  AppListTile(
                    icon: Icons.dns_outlined,
                    title: ref.watch(apiProvider).serverRoot ?? '服务器',
                    subtitle:
                        Uri.tryParse(
                              ref.watch(apiProvider).serverRoot ?? '',
                            )?.scheme ==
                            'http'
                        ? 'HTTP 连接：加密直连密钥会在局域网明文传输'
                        : 'ImageFind 直连模式',
                  ),
                  AppListTile(
                    icon: Icons.key_outlined,
                    title: 'API Token',
                    subtitle: '管理外部访问凭证',
                    onTap: () => context.push('/manage/tokens'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text('退出登录会清理缓存资料和待同步进度；已下载视频保留在本机，可在离线内容中手动删除。'),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => ref.read(sessionProvider.notifier).logout(),
                icon: Icon(Icons.logout_rounded, color: context.colors.error),
                label: Text(
                  '退出登录',
                  style: TextStyle(color: context.colors.error),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _themeSheet(
  BuildContext context,
  WidgetRef ref,
  ThemeMode current,
) => showAppBottomSheet<void>(
  context: context,
  scrollBody: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text('外观', style: context.text.titleLarge),
          ),
          for (final item in const [
            (ThemeMode.system, '跟随系统', Icons.brightness_auto_outlined),
            (ThemeMode.light, '浅色', Icons.light_mode_outlined),
            (ThemeMode.dark, '深色', Icons.dark_mode_outlined),
          ])
            ListTile(
              minTileHeight: context.minTouch,
              leading: Icon(item.$3),
              title: Text(item.$2),
              trailing: current == item.$1
                  ? Icon(Icons.check_rounded, color: context.colors.primary)
                  : null,
              onTap: () {
                ref.read(themeModeProvider.notifier).set(item.$1);
                Navigator.pop(context);
              },
            ),
        ],
      ),
    ),
  ),
);

class _ProfileShortcut extends StatelessWidget {
  const _ProfileShortcut({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: context.minTouch + 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: context.colors.primary),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _CollectionGrid extends StatefulWidget {
  const _CollectionGrid({required this.items, required this.api});
  final List<CollectionRecord> items;
  final ImageFindApi api;
  @override
  State<_CollectionGrid> createState() => _CollectionGridState();
}

class _CollectionGridState extends State<_CollectionGrid> {
  CollectionSortStore? _store;
  CollectionSort _sort = const CollectionSort();
  @override
  void initState() {
    super.initState();
    _loadSort();
  }

  Future<void> _loadSort() async {
    final prefs = await SharedPreferences.getInstance();
    final store = CollectionSortStore(
      prefs,
      widget.api.serverRoot ?? '',
      '${widget.api.transferSession['account'] ?? 'admin'}',
    );
    if (mounted)
      setState(() {
        _store = store;
        _sort = store.effective([]);
      });
  }

  List<CollectionRecord> get _sorted {
    final values = [...widget.items];
    if (_sort.field == 'default') return values;
    values.sort((a, b) {
      var order = switch (_sort.field) {
        'name' => compareNaturalNames(a.name, b.name),
        'added' => a.createdAt.compareTo(b.createdAt),
        _ => a.updatedAt.compareTo(b.updatedAt),
      };
      if (order == 0) order = a.id.compareTo(b.id);
      return _sort.descending ? -order : order;
    });
    return values;
  }

  @override
  Widget build(BuildContext context) {
    final items = _sorted, api = widget.api;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: CollectionSortMenu(
            value: _sort,
            allowInherit: false,
            onChanged: (value) async {
              try {
                await _store?.save('list', value);
                if (mounted)
                  setState(() => _sort = value ?? const CollectionSort());
              } catch (e) {
                if (context.mounted)
                  showMessage(context, '排序保存失败：$e', error: true);
              }
            },
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final count = constraints.maxWidth >= 900
                ? 4
                : constraints.maxWidth >= 620
                ? 3
                : 2;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: items.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: count,
                crossAxisSpacing: 8,
                mainAxisSpacing: 15,
                mainAxisExtent:
                    (constraints.maxWidth - (count - 1) * 8) / count * 9 / 16 +
                    19 +
                    MediaQuery.textScalerOf(context).scale(14) * 1.4 +
                    MediaQuery.textScalerOf(context).scale(12) * 1.4,
              ),
              itemBuilder: (context, index) => InkWell(
                onTap: () => context.push(
                  '/collection/${items[index].id}',
                  extra: items[index],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: MediaCover(
                        api: api,
                        url: items[index].thumbnailUrl,
                        treatment: index % 2,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      items[index].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${items[index].videoCount} 项媒体',
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _GenericApiList extends ConsumerWidget {
  const _GenericApiList({required this.path, required this.emptyTitle});
  final String path;
  final String emptyTitle;
  @override
  Widget build(
    BuildContext context,
    WidgetRef ref,
  ) => CatalogFutureBuilder<List<Map<String, dynamic>>>(
    api: ref.read(apiProvider),
    path: path,
    load: (force) => ref.read(apiProvider).catalogList(path, force: force),
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done && !snapshot.hasData)
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(36),
            child: CircularProgressIndicator(),
          ),
        );
      if (snapshot.hasError)
        return EmptyState(
          icon: Icons.cloud_off_outlined,
          title: '暂时无法载入',
          message: '${snapshot.error}',
        );
      final items = snapshot.data ?? const [];
      if (items.isEmpty)
        return EmptyState(icon: Icons.inventory_2_outlined, title: emptyTitle);
      return GroupSurface(
        children: items
            .map(
              (item) => AppListTile(
                icon: path == 'series'
                    ? Icons.collections_bookmark_outlined
                    : Icons.tag_outlined,
                title: '${item['name'] ?? '未命名'}',
                subtitle:
                    '${item['video_count'] ?? item['tags']?.length ?? 0} 项',
                onTap: () {
                  if (path == 'series') {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => FilteredVideosScreen(
                          title: '${item['name']}',
                          query: {'series': item['name']},
                        ),
                      ),
                    );
                  } else {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          appBar: InlinePageHeader(title: '分类浏览'),
                          body: const SingleChildScrollView(
                            child: TagBrowseList(),
                          ),
                        ),
                      ),
                    );
                  }
                },
              ),
            )
            .toList(),
      );
    },
  );
}

class _VideoCatalog extends ConsumerStatefulWidget {
  const _VideoCatalog({
    super.key,
    this.showMenu = true,
    required this.api,
    required this.emptyTitle,
    this.query = const {},
    this.header,
  });
  final ImageFindApi api;
  final String emptyTitle;
  final Map<String, dynamic> query;
  final bool showMenu;
  final Widget? header;
  @override
  ConsumerState<_VideoCatalog> createState() => _VideoCatalogState();
}

class _VideoCatalogState extends ConsumerState<_VideoCatalog> {
  String _mediaType = 'all';
  bool _listMode = false;
  String get _viewKey => widget.api.catalogKey('media-view', widget.query);
  @override
  void initState() {
    super.initState();
    _loadViewMode();
  }

  Future<void> _loadViewMode() async {
    final key = _viewKey;
    final value = await readListView(widget.api, key);
    if (mounted && key == _viewKey) setState(() => _listMode = value);
  }

  @override
  void didUpdateWidget(covariant _VideoCatalog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api.catalogKey('media-view', oldWidget.query) != _viewKey) {
      _listMode = false;
      _selected.clear();
      _selecting = false;
      _loadViewMode();
    }
  }

  String? _sort;
  bool _selecting = false, _busy = false;
  String? _coverProgress;
  final _selected = <String>{};
  List<VideoRecord> _loaded = const [];

  Future<void> showActions() async {
    final action = await showAppBottomSheet<String>(
      context: context,
      scrollBody: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in const [
              ('refresh', '刷新'),
              ('updated', '最近更新'),
              ('added', '最近加入'),
              ('last_played', '最近播放'),
              ('select', '批量整理'),
            ])
              ListTile(
                title: Text(item.$2),
                onTap: () => Navigator.pop(sheet, item.$1),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'refresh') {
      widget.api.catalogMemory.invalidate(
        (key) => key.startsWith('video-page:'),
      );
    } else if (action == 'select') {
      setState(() => _selecting = true);
    } else {
      setState(() {
        _sort = action;
        _selected.clear();
      });
    }
  }

  void _toggle(String id) {
    if (_busy) return;
    if (!_selected.contains(id) && _selected.length >= 500) {
      showMessage(context, '单次最多选择 500 项');
      return;
    }
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  Future<void> _organize(String action) async {
    if (_busy || _selected.isEmpty) return;
    if (action == 'deleteMedia') {
      await showSystemMediaDeletion(context, widget.api, [
        for (final id in _selected) {'kind': 'video', 'id': id},
      ]);
      if (mounted)
        setState(() {
          _selected.clear();
          _selecting = false;
        });
      widget.api.catalogMemory.invalidate(
        (key) => key.startsWith('video-page:'),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      if (action == 'cover') {
        setState(() => _coverProgress = '设置封面 0 / ${_selected.length}');
        final result = await setFirstPeopleCovers(
          widget.api,
          _selected.toList(),
          onProgress: (done, total) {
            if (mounted) setState(() => _coverProgress = '设置封面 $done / $total');
          },
        );
        if (mounted) {
          setState(() {
            _selected
              ..clear()
              ..addAll(result.failed);
            _selecting = result.failed.isNotEmpty;
            _coverProgress = null;
          });
          showMessage(
            context,
            '已设置 ${result.saved} · 跳过 ${result.skipped} · 失败 ${result.failed.length}',
          );
        }
        return;
      }
      final api = widget.api;
      final items = action == 'collection'
          ? (await api.catalogList(
              'collections',
              force: true,
            )).map((c) => (c['id'].toString(), c['name'].toString())).toList()
          : (await api.catalogList('tag-groups', force: true))
                .expand(
                  (g) => asJsonList(g['tags']).map(
                    (t) => (t['id'].toString(), '${g['name']} / ${t['name']}'),
                  ),
                )
                .toList();
      if (!mounted) return;
      final ids = await showDialog<Set<String>>(
        context: context,
        builder: (_) =>
            _CatalogChoiceDialog(items: items, single: action == 'collection'),
      );
      if (!mounted || ids == null || ids.isEmpty) return;
      if (action == 'replace') {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            scrollable: true,
            titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            title: const Text('替换分类标签？'),
            content: Text('将替换所选 ${_selected.length} 个视频在所选分类组中的标签。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('替换'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }
      if (action == 'collection') {
        await api.postMap(
          'collections/${ids.first}/videos',
          data: {'video_ids': _selected.toList(), 'append': true},
        );
      } else {
        await api.postMap(
          'videos/tags/bulk',
          data: {
            'video_ids': _selected.toList(),
            'tag_ids': ids.toList(),
            'action': action,
          },
        );
      }
      api.catalogMemory.invalidate((key) => !key.startsWith('preferences?'));
      if (mounted) {
        setState(() {
          _selected.clear();
          _selecting = false;
        });
        showMessage(context, '整理已完成');
      }
    } catch (error) {
      if (mounted) showMessage(context, '整理失败，已保留选择：$error', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final query = {
      ...widget.query,
      'media_type': _mediaType,
      if (_sort != null) 'sort': _sort,
    };
    final cacheKey = 'video-page:${api.catalogKey('videos', query)}';
    return PagedCatalog<VideoRecord>(
      key: ValueKey('${api.serverRoot}:$cacheKey'),
      memory: api.catalogMemory,
      cacheKey: cacheKey,
      header: Column(
        children: [
          if (widget.header != null) widget.header!,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                PopupMenuButton<String>(
                  tooltip: '媒体类型',
                  initialValue: _mediaType,
                  onSelected: (value) => setState(() {
                    _mediaType = value;
                    _selected.clear();
                  }),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'all', child: Text('全部媒体')),
                    PopupMenuItem(value: 'video', child: Text('视频')),
                    PopupMenuItem(value: 'image', child: Text('图片')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 14,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(switch (_mediaType) {
                          'video' => '视频',
                          'image' => '图片',
                          _ => '全部媒体',
                        }),
                        const Icon(Icons.expand_more, size: 18),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _listMode ? '网格展示' : '列表展示',
                  icon: Icon(
                    _listMode ? Icons.grid_view : Icons.view_list_outlined,
                  ),
                  onPressed: () async {
                    final value = !_listMode;
                    await saveListView(widget.api, _viewKey, value);
                    if (mounted) setState(() => _listMode = value);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
      toolbar: (context, items) {
        _loaded = items;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _selecting
              ? Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(_coverProgress ?? '已选 ${_selected.length} / 500'),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _selected.addAll(
                                _loaded
                                    .map((v) => v.id)
                                    .where((id) => !_selected.contains(id))
                                    .take(500 - _selected.length),
                              );
                            }),
                      child: const Text('选择已加载视频'),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => setState(_selected.clear),
                      child: const Text('清空选择'),
                    ),
                    PopupMenuButton<String>(
                      enabled: !_busy && _selected.isNotEmpty,
                      onSelected: _organize,
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'collection',
                          child: Text('追加到合集'),
                        ),
                        PopupMenuItem(value: 'add', child: Text('添加分类标签')),
                        PopupMenuItem(value: 'remove', child: Text('移除分类标签')),
                        PopupMenuItem(value: 'replace', child: Text('替换分类标签')),
                        PopupMenuItem(value: 'cover', child: Text('设置封面')),
                        PopupMenuItem(
                          value: 'deleteMedia',
                          child: Text('删除所选媒体…'),
                        ),
                      ],
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('整理'),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _selected.clear();
                              _selecting = false;
                            }),
                      child: const Text('完成'),
                    ),
                    if (_busy) const Text('正在整理…'),
                  ],
                )
              : !widget.showMenu
              ? const SizedBox.shrink()
              : Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    tooltip: '视频菜单',
                    onPressed: showActions,
                    icon: const Icon(Icons.more_horiz),
                  ),
                ),
        );
      },
      listMode: _listMode,
      load: (cursor) => api.videosPage(cursor: cursor, query: query),
      identity: (video) => video.id,
      emptyTitle: widget.emptyTitle,
      itemBuilder: (context, video, index) => _listMode
          ? MediaListTile(
              video: video,
              api: api,
              onTap: () => _selecting
                  ? _toggle(video.id)
                  : context.push(
                      '/player/${video.id}',
                      extra: PlaybackListEntry(video, _loaded),
                    ),
              onLongPress: () => _selecting
                  ? _toggle(video.id)
                  : showVideoActions(context, ref, video),
              trailing: _selecting
                  ? Checkbox(
                      value: _selected.contains(video.id),
                      onChanged: _busy ? null : (_) => _toggle(video.id),
                    )
                  : null,
            )
          : Stack(
              children: [
                MediaCard(
                  video: video,
                  api: api,
                  treatment: index.isEven ? 0 : 1,
                  onTap: () => _selecting
                      ? _toggle(video.id)
                      : context.push(
                          '/player/${video.id}${widget.query['collection_id'] != null ? '?collection=${Uri.encodeComponent(widget.query['collection_id'].toString())}' : ''}',
                          extra: PlaybackListEntry(video, _loaded),
                        ),
                  onLongPress: () => _selecting
                      ? _toggle(video.id)
                      : showVideoActions(context, ref, video),
                ),
                if (_selecting)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Checkbox(
                      value: _selected.contains(video.id),
                      onChanged: _busy ? null : (_) => _toggle(video.id),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _CatalogChoiceDialog extends StatefulWidget {
  const _CatalogChoiceDialog({required this.items, required this.single});
  final List<(String, String)> items;
  final bool single;
  @override
  State<_CatalogChoiceDialog> createState() => _CatalogChoiceDialogState();
}

class _CatalogChoiceDialogState extends State<_CatalogChoiceDialog> {
  final _ids = <String>{};
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
    contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
    title: Text(widget.single ? '选择合集' : '选择分类标签'),
    content: SizedBox(
      width: 400,
      height: 360,
      child: widget.items.isEmpty
          ? const Center(child: Text('暂无可选项目'))
          : ListView.builder(
              itemCount: widget.items.length,
              itemBuilder: (_, index) {
                final item = widget.items[index];
                return CheckboxListTile(
                  title: Text(item.$2),
                  value: _ids.contains(item.$1),
                  onChanged: (_) => setState(() {
                    if (!_ids.remove(item.$1)) {
                      if (widget.single) _ids.clear();
                      _ids.add(item.$1);
                    }
                  }),
                );
              },
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _ids.isEmpty ? null : () => Navigator.pop(context, _ids),
        child: const Text('确定'),
      ),
    ],
  );
}

class FilteredVideosScreen extends ConsumerWidget {
  const FilteredVideosScreen({
    super.key,
    required this.title,
    required this.query,
    this.tag,
  });
  final String title;
  final Map<String, dynamic> query;
  final Map<String, dynamic>? tag;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: InlinePageHeader(
      title: title,
      actions: [
        if (query['tag_ids'] != null || query['collection_id'] != null)
          IconButton(
            tooltip: '上传媒体',
            icon: const Icon(Icons.upload_outlined),
            onPressed: () => uploadIntoPage(context, ref, {
              if (query['tag_ids'] != null)
                'tag_ids': query['tag_ids'].toString().split(','),
              if (query['collection_id'] != null)
                'collection_id': query['collection_id'],
            }),
          ),
      ],
    ),
    body: _VideoCatalog(
      api: ref.watch(apiProvider),
      query: query,
      emptyTitle: '还没有视频',
    ),
  );
}

class TagBrowseList extends ConsumerWidget {
  const TagBrowseList({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(apiProvider);
    return CatalogFutureBuilder<List<Map<String, dynamic>>>(
      api: api,
      path: 'tags',
      load: (force) => api.catalogList('tags', force: force),
      builder: (context, snapshot) {
        if (!snapshot.hasData &&
            snapshot.connectionState != ConnectionState.done)
          return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError)
          return EmptyState(
            icon: Icons.cloud_off_outlined,
            title: '分类加载失败',
            message: '${snapshot.error}',
          );
        final tags = snapshot.data ?? [];
        if (tags.isEmpty)
          return const EmptyState(icon: Icons.tag_outlined, title: '还没有标签');
        return Column(
          children: tags
              .map(
                (tag) => ListTile(
                  title: Text('${tag['name']}'),
                  subtitle: Text(
                    '${tag['video_count'] ?? 0} 部视频${tags.where((t) => t['name'] == tag['name']).length > 1 ? " · ${tag['group_name']}" : ""}',
                  ),
                  trailing: PopupMenuButton<String>(
                    tooltip: '分类菜单',
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'upload', child: Text('上传到此分类')),
                      PopupMenuItem(value: 'examples', child: Text('添加示例视频')),
                      PopupMenuItem(value: 'edit', child: Text('编辑分类')),
                    ],
                    onSelected: (action) => action == 'upload'
                        ? uploadIntoPage(context, ref, {
                            'tag_ids': [tag['id']],
                          })
                        : Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => TagAiScreen(
                                api: api,
                                tag: tag,
                                initialExamples: action == 'examples',
                              ),
                            ),
                          ),
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => FilteredVideosScreen(
                        title: '${tag['name']}',
                        query: {'tag_ids': tag['id']},
                        tag: tag,
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        );
      },
    );
  }
}

// Keep the public screen name used by integrations and widget tests.
class CollectionDetailScreen extends CollectionBrowserScreen {
  const CollectionDetailScreen({
    super.key,
    required super.id,
    super.initial,
    super.parentId,
  });
}

class PersonDetailScreen extends ConsumerStatefulWidget {
  const PersonDetailScreen({super.key, required this.id, this.initial});
  final String id;
  final PersonRecord? initial;
  @override
  ConsumerState<PersonDetailScreen> createState() => _PersonDetailScreenState();
}

class _PersonDetailScreenState extends ConsumerState<PersonDetailScreen> {
  String? _name;
  Map<String, dynamic>? _detail;
  String? _loadError;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final id = widget.id;
    try {
      final data = await ref.read(apiProvider).getMap('people/$id');
      if (mounted && widget.id == id)
        setState(() {
          _detail = data;
          _name = '${data['name']}';
          _loadError = null;
        });
    } catch (error) {
      if (mounted && widget.id == id) setState(() => _loadError = '$error');
    }
  }

  Future<void> _manage() async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => PersonManagementScreen(
          api: ref.read(apiProvider),
          personId: widget.id,
          name: _name ?? widget.initial?.name ?? '人物',
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result != widget.id) {
      context.replace('/person/$result');
    } else {
      await _reload();
    }
  }

  @override
  void didUpdateWidget(covariant PersonDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _name = null;
      _detail = null;
      _loadError = null;
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    final name = _name ?? widget.initial?.name ?? '人物';
    return Scaffold(
      appBar: InlinePageHeader(
        title: name,
        actions: [
          IconButton(
            tooltip: '管理人物',
            onPressed: _manage,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
      body: _VideoCatalog(
        api: api,
        query: {'person_id': widget.id},
        emptyTitle: '还没有关联视频',
        header: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ClipOval(
                    child: SizedBox(
                      width: 72,
                      height: 72,
                      child: MediaCover(
                        api: api,
                        url:
                            _detail?['thumbnail_url'] as String? ??
                            widget.initial?.thumbnailUrl,
                        treatment: 1,
                        borderRadius: 0,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text(name, style: context.text.titleLarge)),
                  OutlinedButton(onPressed: _manage, child: const Text('管理人物')),
                ],
              ),
              if (_loadError != null)
                TextButton(onPressed: _reload, child: Text('$_loadError · 重试')),
              const SectionHeading(title: '出现的视频'),
            ],
          ),
        ),
      ),
    );
  }
}
