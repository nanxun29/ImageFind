import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api.dart';
import 'models.dart';
import 'theme.dart';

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
              if (subtitle != null) ...[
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
                  extra: values[index],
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
    label: '播放 ${video.title}',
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
              api: api,
              url: video.thumbnailUrl,
              treatment: treatment,
              duration: video.durationLabel,
              progress: video.durationMs <= 0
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

class MediaCover extends StatelessWidget {
  const MediaCover({
    super.key,
    required this.api,
    this.url,
    this.treatment = 0,
    this.duration,
    this.progress = 0,
    this.tags = const [],
    this.borderRadius = 12,
  });
  final ImageFindApi api;
  final String? url;
  final int treatment;
  final String? duration;
  final double progress;
  final List<String> tags;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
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
            child: uri.hasScheme
                ? Image.network(
                    uri.toString(),
                    headers: api.mediaHeaders,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => CustomPaint(
                      painter: _CoverPainter(treatment, context.isDark),
                    ),
                  )
                : CustomPaint(
                    painter: _CoverPainter(treatment, context.isDark),
                  ),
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

class _CoverPainter extends CustomPainter {
  const _CoverPainter(this.treatment, this.dark);
  final int treatment;
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    final base = Paint()
      ..color = treatment == 0
          ? (dark ? const Color(0xFF25324A) : const Color(0xFFCBD7EA))
          : (dark ? const Color(0xFF3B2C43) : const Color(0xFFE6D6E2));
    canvas.drawRect(Offset.zero & size, base);
    if (treatment == 0) {
      canvas.drawCircle(
        Offset(size.width * .78, size.height * .72),
        size.height * .34,
        Paint()
          ..color = dark ? const Color(0xFF6081A8) : const Color(0xFF7896BC),
      );
      final path = Path()
        ..moveTo(0, size.height)
        ..lineTo(size.width * .54, size.height * .32)
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..color = dark ? const Color(0xFF172033) : const Color(0xFFA7B8D1),
      );
    } else {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            size.width * .1,
            size.height * .18,
            size.width * .42,
            size.height * .64,
          ),
          const Radius.circular(18),
        ),
        Paint()
          ..color = dark ? const Color(0xFF71516B) : const Color(0xFFB47B9A),
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(size.width * .73, size.height * .48),
          width: size.width * .43,
          height: size.height * .36,
        ),
        Paint()
          ..color = dark ? const Color(0xFFB87968) : const Color(0xFFD8A189),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CoverPainter oldDelegate) =>
      oldDelegate.treatment != treatment || oldDelegate.dark != dark;
}

class AsyncPane<T> extends StatelessWidget {
  const AsyncPane({
    super.key,
    required this.value,
    required this.data,
    this.onRetry,
    this.emptyMessage = '这里还没有内容',
  });
  final AsyncValue<T> value;
  final Widget Function(T value) data;
  final VoidCallback? onRetry;
  final String emptyMessage;

  @override
  Widget build(BuildContext context) => value.when(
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

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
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
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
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
    subtitle: subtitle == null && progress == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (subtitle != null)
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
      backgroundColor: error ? context.colors.error : null,
      behavior: SnackBarBehavior.floating,
    ),
  );
}
