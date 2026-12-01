import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api.dart';
import 'models.dart';
import 'theme.dart';
import 'state.dart';

abstract final class AppSpacing {
  static const phoneGutter = 6.0;
  static const tabletGutter = 22.0;
}

class ResponsiveValue extends StatelessWidget {
  const ResponsiveValue({
    super.key,
    required this.compact,
    this.medium,
    required this.expanded,
  });
  final Widget compact;
  final Widget? medium;
  final Widget expanded;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => constraints.maxWidth >= 840
        ? expanded
        : constraints.maxWidth >= 600
        ? medium ?? expanded
        : compact,
  );
}

class AppPage extends StatelessWidget {
  const AppPage({
    super.key,
    required this.child,
    this.paddingTop = 0,
    this.safeBottom = true,
    this.scrollable = true,
  });
  final Widget child;
  final double paddingTop;
  final bool safeBottom;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final gutter = width < 600
        ? AppSpacing.phoneGutter
        : AppSpacing.tabletGutter;
    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        paddingTop,
        gutter,
        safeBottom ? 18 : 0,
      ),
      child: child,
    );
    return SafeArea(
      top: false,
      bottom: safeBottom,
      child: scrollable
          ? CustomScrollView(slivers: [SliverToBoxAdapter(child: content)])
          : content,
    );
  }
}

class InlinePageHeader extends StatelessWidget implements PreferredSizeWidget {
  const InlinePageHeader({
    super.key,
    required this.title,
    this.actions = const [],
    this.showBack = true,
  });
  final String title;
  final List<Widget> actions;
  final bool showBack;
  @override
  Size get preferredSize => const Size.fromHeight(52);

  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: 52,
    automaticallyImplyLeading: showBack,
    leadingWidth: 50,
    titleSpacing: showBack ? 0 : 12,
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    actions: actions,
  );
}

class SectionHeading extends StatelessWidget {
  const SectionHeading({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    this.onAction,
  });
  final String title;
  final String? subtitle;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 22, 6, 9),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: context.text.titleLarge),
              if (subtitle?.isNotEmpty ?? false) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle!,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (action != null)
          TextButton(onPressed: onAction, child: Text(action!)),
      ],
    ),
  );
}

class MediaGrid extends StatelessWidget {
  const MediaGrid({
    super.key,
    required this.items,
    required this.api,
    this.maxItems,
    this.onTap,
    this.onLongPress,
  });
  final List<VideoRecord> items;
  final ImageFindApi api;
  final int? maxItems;
  final void Function(VideoRecord video)? onTap;
  final void Function(VideoRecord video)? onLongPress;

  @override
  Widget build(BuildContext context) {
    final values = maxItems == null ? items : items.take(maxItems!).toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 1100
            ? 4
            : width >= 720
            ? 3
            : 2;
        const spacing = 8.0;
        final cardWidth = (width - spacing * (columns - 1)) / columns;
        final titleStyle = context.text.bodyMedium?.copyWith(
          fontWeight: FontWeight.w600,
          height: 1.36,
        );
        final scaledFontSize = MediaQuery.textScalerOf(
          context,
        ).scale(titleStyle?.fontSize ?? 14);
        final titleHeight = scaledFontSize * (titleStyle?.height ?? 1.36) * 2;
        return GridView.builder(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: values.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: spacing,
            mainAxisSpacing: 15,
            mainAxisExtent: cardWidth * 9 / 16 + 7 + titleHeight + 4,
          ),
          itemBuilder: (context, index) => MediaCard(
            video: values[index],
            api: api,
            treatment: index.isEven ? 0 : 1,
            onTap: () {
              if (onTap != null) {
                onTap!(values[index]);
              } else {
                context.push(
                  '/player/${values[index].id}',
                  extra: PlaybackListEntry(values[index], values),
                );
              }
            },
            onLongPress: onLongPress == null
                ? null
                : () => onLongPress!(values[index]),
          ),
        );
      },
    );
  }
}

class MediaListTile extends StatelessWidget {
  const MediaListTile({
    super.key,
    required this.video,
    required this.api,
    this.onTap,
    this.onLongPress,
    this.trailing,
  });
  final VideoRecord video;
  final ImageFindApi api;
  final VoidCallback? onTap, onLongPress;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
    leading: SizedBox(
      width: 80,
      height: 56,
      child: MediaCover(api: api, url: video.thumbnailUrl),
    ),
    title: Text(video.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text(
      '${video.isImage ? '图片' : formatDuration(video.durationMs)} · ${(video.sizeBytes / 1048576).toStringAsFixed(1)} MB${video.updatedAt.isEmpty ? '' : '\n${video.updatedAt.split('T').first.split(' ').first}'}',
    ),
    trailing: trailing,
    onTap: onTap,
    onLongPress: onLongPress,
  );
}

class MediaCard extends StatelessWidget {
  const MediaCard({
    super.key,
    required this.video,
    required this.api,
    required this.treatment,
    this.onTap,
    this.onLongPress,
  });
  final VideoRecord video;
  final ImageFindApi api;
  final int treatment;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '${video.isImage ? '查看图片' : '播放'} ${video.title}',
    child: InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: MediaCover(
              fit: BoxFit.contain,
              api: api,
              url: video.isImage
                  ? (video.previewUrl ?? video.thumbnailUrl)
                  : video.thumbnailUrl,
              treatment: treatment,
              duration: video.isImage ? null : video.durationLabel,
              progress: video.isImage || video.durationMs <= 0
                  ? 0
                  : (video.progressMs / video.durationMs)
                        .clamp(0.0, 1.0)
                        .toDouble(),
              tags: video.tags.take(2).toList(),
            ),
          ),
          const SizedBox(height: 7),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              video.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.text.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                height: 1.36,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class MediaCover extends ConsumerWidget {
  const MediaCover({
    super.key,
    required this.api,
    this.url,
    this.treatment = 0,
    this.duration,
    this.progress = 0,
    this.tags = const [],
    this.borderRadius = 12,
    this.fit = BoxFit.cover,
  });
  final ImageFindApi api;
  final String? url;
  final int treatment;
  final String? duration;
  final double progress;
  final List<String> tags;
  final double borderRadius;
  final BoxFit fit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final masked = ref.watch(maskCoversProvider).valueOrNull ?? false;
    final uri = api.thumbnailUri(url);
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: context.isDark
                ? const Color(0xFF202632)
                : const Color(0xFFDDE4EF),
            child: masked
                ? const Center(
                    child: Icon(
                      Icons.visibility_off_outlined,
                      semanticLabel: '封面已遮罩',
                    ),
                  )
                : url?.isNotEmpty == true && uri.hasScheme
                ? LayoutBuilder(
                    builder: (context, constraints) =>
                        api.networkUnavailable.value
                        ? _OfflineCover(api: api, url: url!, fit: fit)
                        : Image.network(
                            uri.toString(),
                            headers: api.mediaHeaders,
                            fit: fit,
                            cacheWidth:
                                (constraints.maxWidth *
                                        MediaQuery.devicePixelRatioOf(context))
                                    .clamp(1, 1024)
                                    .round(),
                            loadingBuilder: (_, child, progress) =>
                                progress == null
                                ? child
                                : const _CoverPlaceholder(label: '封面加载中'),
                            errorBuilder: (_, _, _) =>
                                _OfflineCover(api: api, url: url!, fit: fit),
                          ),
                  )
                : const _CoverPlaceholder(label: '暂无封面'),
          ),
          if (tags.isNotEmpty)
            Positioned(
              top: 6,
              left: 6,
              child: Wrap(
                spacing: 4,
                children: tags
                    .map(
                      (tag) => Container(
                        constraints: const BoxConstraints(maxWidth: 76),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          tag,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
          if (duration != null)
            Positioned(
              right: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  duration!,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          if (progress > 0)
            Align(
              alignment: Alignment.bottomLeft,
              child: FractionallySizedBox(
                widthFactor: progress.clamp(0.0, 1.0).toDouble(),
                child: Container(height: 3, color: context.colors.primary),
              ),
            ),
        ],
      ),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    excludeSemantics: true,
    child: LayoutBuilder(
      builder: (context, constraints) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.video_library_outlined,
              size: constraints.maxHeight < 36 ? 16 : 24,
              color: context.colors.onSurfaceVariant,
            ),
            if (constraints.maxHeight >= 56 && constraints.maxWidth >= 80) ...[
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.labelSmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class AsyncPane<T> extends StatelessWidget {
  const AsyncPane({
    super.key,
    required this.value,
    required this.data,
    this.onRetry,
    this.emptyMessage = '暂无内容',
  });
  final AsyncValue<T> value;
  final Widget Function(T value) data;
  final VoidCallback? onRetry;
  final String emptyMessage;

  @override
  Widget build(BuildContext context) {
    if (value.hasValue) return data(value.value as T);
    return value.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(36),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => EmptyState(
        icon: Icons.cloud_off_outlined,
        title: '暂时无法载入',
        message: '$error',
        action: onRetry == null
            ? null
            : FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
      ),
      data: data,
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message = '',
    this.action,
  });
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 46),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: context.colors.primary),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: context.text.titleLarge,
            ),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    ),
  );
}

class GroupSurface extends StatelessWidget {
  const GroupSurface({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.colors.surface,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Theme.of(context).dividerColor),
    ),
    child: Column(
      children: [
        for (var i = 0; i < children.length; i++) ...[
          children[i],
          if (i < children.length - 1)
            Divider(
              height: 1,
              indent: 62,
              color: Theme.of(context).dividerColor,
            ),
        ],
      ],
    ),
  );
}

class AppListTile extends StatelessWidget {
  const AppListTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.iconColor,
    this.progress,
    this.progressLabel,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? iconColor;

  /// Determinate 0..1 bar under the subtitle, for transfer rows.
  final double? progress;
  final String? progressLabel;
  @override
  Widget build(BuildContext context) => ListTile(
    minTileHeight: context.minTouch + 16,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
    leading: Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: (iconColor ?? context.colors.primary).withValues(alpha: .11),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, color: iconColor ?? context.colors.primary, size: 21),
    ),
    title: Text(
      title,
      style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
    ),
    subtitle: (subtitle == null || subtitle!.isEmpty) && progress == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (subtitle?.isNotEmpty ?? false)
                Text(
                  subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              if (progress != null) ...[
                const SizedBox(height: 7),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: progress!.clamp(0.0, 1.0),
                    minHeight: 4,
                    backgroundColor: context.colors.surfaceContainerHighest,
                  ),
                ),
                if (progressLabel != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      progressLabel!,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ],
          ),
    trailing:
        trailing ??
        (onTap == null
            ? null
            : const Icon(Icons.chevron_right_rounded, size: 21)),
    onTap: onTap,
  );
}

void showMessage(BuildContext context, String message, {bool error = false}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: Duration(seconds: error ? 5 : 3),
      showCloseIcon: true,
      backgroundColor: error ? context.colors.error : null,
      behavior: SnackBarBehavior.floating,
    ),
  );
}

/// Retains previous content while a cached read is revalidated.
class CatalogFutureBuilder<T> extends StatefulWidget {
  const CatalogFutureBuilder({
    super.key,
    required this.api,
    required this.path,
    required this.load,
    required this.builder,
    this.query,
  });
  final ImageFindApi api;
  final String path;
  final Map<String, dynamic>? query;
  final Future<T> Function(bool force) load;
  final AsyncWidgetBuilder<T> builder;
  @override
  State<CatalogFutureBuilder<T>> createState() =>
      _CatalogFutureBuilderState<T>();
}

class _CatalogFutureBuilderState<T> extends State<CatalogFutureBuilder<T>> {
  late Future<T> _future;
  bool _visible = true, _sessionChanged = false;
  T? _lastData;
  late int _session;
  StreamSubscription<String>? _subscription;
  String get _key => widget.api.catalogKey(widget.path, widget.query);
  Future<T> _request(bool force) {
    final future = Future<T>.sync(() => widget.load(force));
    // A cache notification may replace this future before the next frame.
    unawaited(future.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    return future;
  }

  @override
  void initState() {
    super.initState();
    widget.api.catalogMemory.pin(_key);
    _session = widget.api.catalogMemory.generation;
    _future = _request(false);
    _listen();
  }

  void _listen() {
    _subscription = widget.api.catalogMemory.changes.listen((key) {
      if (!mounted || (key != _key && key != '*')) return;
      if (_session != widget.api.catalogMemory.generation) {
        _session = widget.api.catalogMemory.generation;
        _lastData = null;
        setState(() => _sessionChanged = true);
        return;
      }
      if (!_visible) return;
      if (widget.api.catalogMemory.error(key) != null &&
          widget.api.catalogMemory.peek<Object>(key) == null)
        return;
      setState(() {
        _future = _request(false);
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible != _visible) {
      if (visible) {
        widget.api.catalogMemory.pin(_key);
        _sessionChanged = false;
        _future = _request(false);
      } else {
        widget.api.catalogMemory.unpin(_key);
      }
    }
    _visible = visible;
  }

  @override
  void didUpdateWidget(covariant CatalogFutureBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.api != widget.api ||
        oldWidget.api.catalogKey(oldWidget.path, oldWidget.query) != _key) {
      if (_visible) {
        oldWidget.api.catalogMemory.unpin(
          oldWidget.api.catalogKey(oldWidget.path, oldWidget.query),
        );
        widget.api.catalogMemory.pin(_key);
      }
      _lastData = null;
      _sessionChanged = false;
      _session = widget.api.catalogMemory.generation;
      if (oldWidget.api != widget.api) {
        _subscription?.cancel();
        _listen();
      }
      _future = _request(false);
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    if (_visible) widget.api.catalogMemory.unpin(_key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _sessionChanged
      ? const EmptyState(
          icon: Icons.cloud_off_outlined,
          title: '会话已切换',
          message: '请重新进入页面。',
        )
      : CatalogFeedback(
          api: widget.api,
          path: widget.path,
          query: widget.query,
          retry: () => setState(() {
            _future = _request(true);
          }),
          child: FutureBuilder<T>(
            key: ValueKey('$_session:$_key'),
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.hasData) _lastData = snapshot.data;
              if (!snapshot.hasData && _lastData != null)
                return widget.builder(
                  context,
                  AsyncSnapshot<T>.withData(
                    snapshot.connectionState,
                    _lastData as T,
                  ),
                );
              return widget.builder(context, snapshot);
            },
          ),
        );
}

class CatalogFeedback extends StatelessWidget {
  const CatalogFeedback({
    super.key,
    required this.api,
    required this.path,
    required this.child,
    required this.retry,
    this.query,
  });
  final ImageFindApi api;
  final String path;
  final Map<String, dynamic>? query;
  final Widget child;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) {
    final key = api.catalogKey(path, query);
    return StreamBuilder<String>(
      stream: api.catalogMemory.changes.where((changed) => changed == key),
      builder: (context, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (api.catalogMemory.error(key) != null &&
              api.catalogMemory.peek<Object>(key) != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  const Expanded(child: Text('更新失败，已保留当前内容')),
                  TextButton(onPressed: retry, child: const Text('重试')),
                ],
              ),
            ),
          Flexible(fit: FlexFit.loose, child: child),
        ],
      ),
    );
  }
}

class CatalogListPane<T> extends StatelessWidget {
  const CatalogListPane({
    super.key,
    required this.api,
    required this.path,
    required this.load,
    required this.data,
  });
  final ImageFindApi api;
  final String path;
  final Future<T> Function(bool) load;
  final Widget Function(T) data;
  @override
  Widget build(BuildContext context) => CatalogFutureBuilder<T>(
    api: api,
    path: path,
    load: load,
    builder: (context, snapshot) {
      if (snapshot.hasData) return data(snapshot.data as T);
      if (snapshot.hasError)
        return EmptyState(
          icon: Icons.cloud_off_outlined,
          title: '暂时无法载入',
          message: '${snapshot.error}',
          action: TextButton(
            onPressed: () => api.catalogMemory.invalidate(
              (key) => key == api.catalogKey(path),
            ),
            child: const Text('重试'),
          ),
        );
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(36),
          child: CircularProgressIndicator(),
        ),
      );
    },
  );
}

class _OfflineCover extends StatelessWidget {
  const _OfflineCover({
    required this.api,
    required this.url,
    required this.fit,
  });
  final ImageFindApi api;
  final String url;
  final BoxFit fit;
  @override
  Widget build(BuildContext context) => FutureBuilder<File?>(
    future: api.offlineNamespace == null
        ? Future.value(null)
        : api.offlineCatalog?.image(api.offlineNamespace!, url),
    builder: (context, snapshot) => snapshot.data == null
        ? const _CoverPlaceholder(label: '暂无本地封面')
        : Image.file(
            snapshot.data!,
            fit: fit,
            errorBuilder: (_, _, _) => const _CoverPlaceholder(label: '暂无本地封面'),
          ),
  );
}
