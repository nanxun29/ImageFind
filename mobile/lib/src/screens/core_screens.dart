import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../video_actions.dart';
import '../widgets.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feed = ref.watch(homeProvider);
    final api = ref.watch(apiProvider);
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () => ref.refresh(homeProvider.future),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              pinned: true,
              floating: true,
              toolbarHeight: 62,
              titleSpacing: 6,
              title: Row(
                children: [
                  Semantics(
                    button: true,
                    label: '我的',
                    child: InkWell(
                      onTap: () => context.go('/profile'),
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: context.colors.primary,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          '南',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: InkWell(
                      onTap: () => context.go('/search'),
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: context.colors.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Theme.of(context).dividerColor,
                          ),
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
                  onSelected: (value) {
                    if (value == 2) context.go('/library?tab=collections');
                    if (value == 3) context.go('/library?tab=people');
                    if (value == 4) context.go('/library?tab=videos');
                  },
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                  0,
                  MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                  22,
                ),
                child: AsyncPane<HomeFeed>(
                  value: feed,
                  onRetry: () => ref.invalidate(homeProvider),
                  data: (value) {
                    if (value.recent.isEmpty &&
                        value.continueWatching.isEmpty) {
                      return EmptyState(
                        icon: Icons.video_library_outlined,
                        title: '资料库还是空的',
                        message: '添加本地目录、WebDAV 或 AList，扫描完成后就能浏览和搜索自己的影像。',
                        action: FilledButton(
                          onPressed: () => context.push('/manage/sources'),
                          child: const Text('添加第一个数据源'),
                        ),
                      );
                    }
                    return Column(
                      children: [
                        if (value.continueWatching.isNotEmpty) ...[
                          SectionHeading(
                            title: '继续观看',
                            subtitle:
                                '${value.continueWatching.length} 个未看完的视频',
                          ),
                          MediaGrid(
                            items: value.continueWatching,
                            api: api,
                            maxItems: 6,
                            onLongPress: (video) =>
                                showVideoActions(context, ref, video),
                          ),
                        ],
                        SectionHeading(
                          title: '最近加入',
                          subtitle: '你的私人媒体库',
                          action: '查看全部',
                          onAction: () => context.go('/library'),
                        ),
                        MediaGrid(
                          items: value.recent,
                          api: api,
                          maxItems: 10,
                          onLongPress: (video) =>
                              showVideoActions(context, ref, video),
                        ),
                        if (value.collections.isNotEmpty) ...[
                          const SectionHeading(title: '合集'),
                          _CollectionStrip(items: value.collections, api: api),
                        ],
                        if (value.people.isNotEmpty) ...[
                          const SectionHeading(title: '人物'),
                          _PeopleStrip(items: value.people, api: api),
                        ],
                        if (value.unorganized.isNotEmpty) ...[
                          const SectionHeading(
                            title: '待整理',
                            subtitle: '还没有系列、人物或标签的信息',
                          ),
                          MediaGrid(
                            items: value.unorganized,
                            api: api,
                            maxItems: 6,
                            onLongPress: (video) =>
                                showVideoActions(context, ref, video),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeChannels extends StatefulWidget {
  const _HomeChannels({required this.onSelected});
  final ValueChanged<int> onSelected;
  @override
  State<_HomeChannels> createState() => _HomeChannelsState();
}

class _HomeChannelsState extends State<_HomeChannels> {
  int selected = 0;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 46,
    child: Row(
      children: ['推荐', '最近', '合集', '人物', '待整理'].asMap().entries.map((entry) {
        final active = selected == entry.key;
        return Expanded(
          child: InkWell(
            onTap: () {
              setState(() => selected = entry.key);
              widget.onSelected(entry.key);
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
  const SearchScreen({super.key});
  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _query = TextEditingController();
  bool _loading = false;
  bool _searched = false;
  String? _error;
  List<SearchHit> _hits = const [];
  String _type = 'all';
  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(apiProvider);
    final filtered = _type == 'all'
        ? _hits
        : _hits
              .where(
                (hit) =>
                    _type == 'videos' ? hit.positionMs == 0 : hit.kind == _type,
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
                TextButton(
                  onPressed: _loading ? null : _search,
                  child: const Text('搜索'),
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
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
              ? EmptyState(
                  icon: Icons.search_off_rounded,
                  title: '搜索没有完成',
                  message: _error!,
                  action: FilledButton.tonal(
                    onPressed: _search,
                    child: const Text('重试'),
                  ),
                )
              : !_searched
              ? const EmptyState(
                  icon: Icons.manage_search_rounded,
                  title: '找到记忆里的那一刻',
                  message: '可以描述画面、输入字幕文字、人物或片名；结果会告诉你为什么命中。',
                )
              : filtered.isEmpty
              ? const EmptyState(
                  icon: Icons.search_off_rounded,
                  title: '没有找到相关内容',
                  message: '换一个更完整的描述，或减少筛选条件再试。',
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
      ],
    );
    if (MediaQuery.sizeOf(context).width < 840 || filtered.isEmpty)
      return Scaffold(body: searchPane);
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

  Future<void> _search({String? imageId}) async {
    FocusScope.of(context).unfocus();
    if (_query.text.trim().isEmpty && imageId == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await ref
          .read(apiProvider)
          .search(_query.text, imageId: imageId);
      if (mounted)
        setState(() {
          _hits = results;
          _searched = true;
          _loading = false;
        });
    } on ApiException catch (error) {
      if (mounted)
        setState(() {
          _error = error.message;
          _loading = false;
          _searched = true;
        });
    }
  }

  Future<void> _pickImage() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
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
    final image = await ImagePicker().pickImage(
      source: source,
      maxWidth: 2048,
      imageQuality: 92,
    );
    if (image == null || !mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final imageId = await ref.read(apiProvider).uploadQueryImage(image.path);
      if (!mounted) return;
      await _search(imageId: imageId);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _searched = true;
        _error = error.message;
      });
    }
  }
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
      onTap: () => context.push(
        '/player/${hit.video.id}?t=${hit.positionMs}',
        extra: hit.video,
      ),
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
                  duration: formatDuration(hit.positionMs),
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
                  duration: formatDuration(hit.positionMs),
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
                onPressed: () => context.push(
                  '/player/${hit.video.id}?t=${hit.positionMs}',
                  extra: hit.video,
                ),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text('从 ${formatDuration(hit.positionMs)} 播放'),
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

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, this.initialTab});
  final String? initialTab;
  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  late String tab = _libraryTab(widget.initialTab);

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
      'collections' => AsyncPane<List<CollectionRecord>>(
        value: ref.watch(collectionsProvider),
        onRetry: () => ref.invalidate(collectionsProvider),
        data: (items) => items.isEmpty
            ? const EmptyState(
                icon: Icons.collections_bookmark_outlined,
                title: '还没有合集',
                message: '可以把相关视频整理到同一个合集中。',
              )
            : _CollectionGrid(items: items, api: api),
      ),
      'people' => AsyncPane<List<PersonRecord>>(
        value: ref.watch(peopleProvider),
        onRetry: () => ref.invalidate(peopleProvider),
        data: (items) => items.isEmpty
            ? const EmptyState(
                icon: Icons.people_outline_rounded,
                title: '还没有识别到人物',
                message: '人物模型完成索引后会显示在这里。',
              )
            : _PeopleGrid(items: items, api: api),
      ),
      'series' => _GenericApiList(path: 'series', emptyTitle: '还没有系列'),
      'tags' => _GenericApiList(path: 'tag-groups', emptyTitle: '还没有标签组'),
      _ => AsyncPane<List<VideoRecord>>(
        value: ref.watch(videosProvider),
        onRetry: () => ref.invalidate(videosProvider),
        data: (items) => items.isEmpty
            ? const EmptyState(
                icon: Icons.video_library_outlined,
                title: '资料库还是空的',
                message: '先添加数据源并完成一次扫描。',
              )
            : MediaGrid(
                items: items,
                api: api,
                onLongPress: (video) => showVideoActions(context, ref, video),
              ),
      ),
    };
    return Scaffold(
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
                    onPressed: () => showMessage(context, '排序和批量整理入口'),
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
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                children: [
                  for (final item in const [
                    ('videos', '视频'),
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
                        onSelected: (_) => setState(() => tab = item.$1),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                  7,
                  MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
                  24,
                ),
                child: body,
              ),
            ),
          ],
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
    return Scaffold(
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
                    child: const Text(
                      '南',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('管理员', style: context.text.titleLarge),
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
                    onTap: () => context.go('/library'),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: _ProfileShortcut(
                    icon: Icons.download_for_offline_outlined,
                    label: '离线内容',
                    onTap: () => context.push('/manage/transfers'),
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
                            const SizedBox(height: 3),
                            Text(
                              '数据源、传输、索引和系统维护',
                              style: context.text.bodySmall?.copyWith(
                                color: context.colors.onPrimaryContainer,
                              ),
                            ),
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
                  icon: Icons.play_circle_outline_rounded,
                  title: '自动连播',
                  subtitle: '播完后继续相关内容',
                  trailing: Switch.adaptive(
                    value: true,
                    onChanged: (value) => ref
                        .read(apiProvider)
                        .updatePreferences({'autoplay': value})
                        .catchError((_) {}),
                  ),
                ),
                AppListTile(
                  icon: Icons.visibility_off_outlined,
                  title: '隐私遮罩',
                  subtitle: '浏览时模糊所有封面',
                  trailing: Switch.adaptive(
                    value: false,
                    onChanged: (value) => ref
                        .read(apiProvider)
                        .updatePreferences({'mask_covers': value})
                        .catchError((_) {}),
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
                  onTap: () => showMessage(context, '服务器连接正常'),
                ),
                AppListTile(
                  icon: Icons.password_rounded,
                  title: '安全与密码',
                  subtitle: '更新管理员凭据',
                  onTap: () => context.push('/manage/security'),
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
    );
  }
}

Future<void> _themeSheet(
  BuildContext context,
  WidgetRef ref,
  ThemeMode current,
) => showModalBottomSheet<void>(
  context: context,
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

class _CollectionStrip extends StatelessWidget {
  const _CollectionStrip({required this.items, required this.api});
  final List<CollectionRecord> items;
  final ImageFindApi api;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 154,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(width: 8),
      itemBuilder: (context, index) => SizedBox(
        width: 194,
        child: InkWell(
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
            ],
          ),
        ),
      ),
    ),
  );
}

class _PeopleStrip extends StatelessWidget {
  const _PeopleStrip({required this.items, required this.api});
  final List<PersonRecord> items;
  final ImageFindApi api;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 112,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(width: 12),
      itemBuilder: (context, index) => SizedBox(
        width: 78,
        child: InkWell(
          onTap: () =>
              context.push('/person/${items[index].id}', extra: items[index]),
          child: Column(
            children: [
              ClipOval(
                child: SizedBox(
                  width: 70,
                  height: 70,
                  child: MediaCover(
                    api: api,
                    url: items[index].thumbnailUrl,
                    treatment: index % 2,
                    borderRadius: 0,
                  ),
                ),
              ),
              const SizedBox(height: 7),
              Text(
                items[index].name,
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
    ),
  );
}

class _CollectionGrid extends StatelessWidget {
  const _CollectionGrid({required this.items, required this.api});
  final List<CollectionRecord> items;
  final ImageFindApi api;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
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
          childAspectRatio: 1.28,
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
                '${items[index].videoCount} 个视频',
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _PeopleGrid extends StatelessWidget {
  const _PeopleGrid({required this.items, required this.api});
  final List<PersonRecord> items;
  final ImageFindApi api;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final count = constraints.maxWidth >= 900
          ? 6
          : constraints.maxWidth >= 620
          ? 4
          : 3;
      return GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: count,
          crossAxisSpacing: 9,
          mainAxisSpacing: 15,
          childAspectRatio: .83,
        ),
        itemBuilder: (context, index) => InkWell(
          onTap: () =>
              context.push('/person/${items[index].id}', extra: items[index]),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 1,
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
                '${items[index].faceCount} 张人脸',
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _GenericApiList extends ConsumerWidget {
  const _GenericApiList({required this.path, required this.emptyTitle});
  final String path;
  final String emptyTitle;
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: ref.read(apiProvider).getList(path),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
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
            return EmptyState(
              icon: Icons.inventory_2_outlined,
              title: emptyTitle,
              message: '创建或整理后会显示在这里。',
            );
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
                    onTap: () {},
                  ),
                )
                .toList(),
          );
        },
      );
}

class CollectionDetailScreen extends ConsumerWidget {
  const CollectionDetailScreen({super.key, required this.id, this.initial});
  final String id;
  final CollectionRecord? initial;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(eventRevisionProvider);
    return Scaffold(
      appBar: InlinePageHeader(
        title: initial?.name ?? '合集',
        actions: [
          IconButton(
            onPressed: () => showMessage(context, '合集操作'),
            icon: const Icon(Icons.more_horiz_rounded),
          ),
        ],
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: ref.read(apiProvider).getMap('collections/$id'),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError)
            return EmptyState(
              icon: Icons.cloud_off_outlined,
              title: '无法载入合集',
              message: '${snapshot.error}',
            );
          final data = snapshot.data ?? const {};
          final collection = CollectionRecord.fromJson(data);
          final videos = asJsonList(
            data['videos'],
          ).map(VideoRecord.fromJson).toList();
          return ListView(
            padding: EdgeInsets.fromLTRB(
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              12,
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              24,
            ),
            children: [
              Text(collection.name, style: context.text.headlineMedium),
              if (collection.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  collection.description,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              MediaGrid(
                items: videos,
                api: ref.read(apiProvider),
                onLongPress: (video) => showVideoActions(context, ref, video),
              ),
            ],
          );
        },
      ),
    );
  }
}

class PersonDetailScreen extends ConsumerWidget {
  const PersonDetailScreen({super.key, required this.id, this.initial});
  final String id;
  final PersonRecord? initial;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(eventRevisionProvider);
    return Scaffold(
      appBar: InlinePageHeader(
        title: initial?.name ?? '人物',
        actions: [
          IconButton(
            onPressed: () => showMessage(context, '人物编辑入口'),
            icon: const Icon(Icons.more_horiz_rounded),
          ),
        ],
      ),
      body: FutureBuilder<List<VideoRecord>>(
        future: ref.read(apiProvider).videos(query: {'has_people': true}),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done)
            return const Center(child: CircularProgressIndicator());
          if (snapshot.hasError)
            return EmptyState(
              icon: Icons.cloud_off_outlined,
              title: '无法载入人物',
              message: '${snapshot.error}',
            );
          return ListView(
            padding: EdgeInsets.fromLTRB(
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              12,
              MediaQuery.sizeOf(context).width < 600 ? 6 : 22,
              24,
            ),
            children: [
              Row(
                children: [
                  ClipOval(
                    child: SizedBox(
                      width: 72,
                      height: 72,
                      child: MediaCover(
                        api: ref.read(apiProvider),
                        url: initial?.thumbnailUrl,
                        treatment: 1,
                        borderRadius: 0,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          initial?.name ?? '待命名人物',
                          style: context.text.titleLarge,
                        ),
                        Text(
                          '${initial?.faceCount ?? 0} 张人脸',
                          style: context.text.bodySmall?.copyWith(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton(
                    onPressed: () => showMessage(context, '人物重命名'),
                    child: const Text('编辑'),
                  ),
                ],
              ),
              const SectionHeading(title: '出现的视频'),
              MediaGrid(
                items: snapshot.data ?? const [],
                api: ref.read(apiProvider),
                onLongPress: (video) => showVideoActions(context, ref, video),
              ),
            ],
          );
        },
      ),
    );
  }
}
