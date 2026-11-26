import 'package:flutter/material.dart';

/// The list shows identity and progress; diagnostics belong to the detail sheet.
class TransferTile extends StatelessWidget {
  const TransferTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.onTap,
    required this.onSelect,
    this.selecting = false,
    this.selected = false,
    this.progress,
    this.action,
    this.actionIcon,
    this.actionLabel,
    this.onMore,
    this.transport,
  });
  final String title, subtitle;
  final String? transport;
  final Widget cover;
  final VoidCallback onTap, onSelect;
  final bool selecting, selected;
  final double? progress;
  final VoidCallback? action, onMore;
  final IconData? actionIcon;
  final String? actionLabel;
  @override
  Widget build(BuildContext context) => Material(
    color: selected
        ? Theme.of(context).colorScheme.primaryContainer
        : Theme.of(context).colorScheme.surface,
    child: InkWell(
      onTap: selecting ? onSelect : onTap,
      onLongPress: onSelect,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            if (selecting)
              Checkbox(value: selected, onChanged: (_) => onSelect()),
            if (!selecting || MediaQuery.sizeOf(context).width >= 360) cover,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      if (transport != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Tooltip(
                            message: transport == 'direct'
                                ? '来源直连'
                                : transport == 'proxy'
                                ? '服务器中转'
                                : '链路尚未记录',
                            child: Semantics(
                              label: transport == 'direct'
                                  ? '来源直连'
                                  : transport == 'proxy'
                                  ? '服务器中转'
                                  : '链路尚未记录',
                              child: Icon(
                                transport == 'direct'
                                    ? Icons.link
                                    : transport == 'proxy'
                                    ? Icons.alt_route
                                    : Icons.help_outline,
                                size: 16,
                                color: transport == 'direct'
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (progress != null) ...[
                    const SizedBox(height: 7),
                    LinearProgressIndicator(
                      value: progress!.clamp(0, 1),
                      minHeight: 3,
                    ),
                  ],
                ],
              ),
            ),
            if (!selecting && onMore != null)
              IconButton(
                tooltip: '更多',
                onPressed: onMore,
                icon: const Icon(Icons.more_horiz),
              ),
            if (!selecting && (action != null || onMore == null))
              IconButton(
                tooltip: actionLabel ?? '查看详情',
                onPressed: action ?? onTap,
                icon: Icon(actionIcon ?? Icons.more_horiz),
              ),
          ],
        ),
      ),
    ),
  );
}
