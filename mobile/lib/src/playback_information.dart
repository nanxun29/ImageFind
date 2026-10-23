import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'update_coalescing.dart';

String formatBitrate(int bitrate) =>
    bitrate > 0 ? '${(bitrate / 1000000).toStringAsFixed(2)} Mbps' : '未知';

class PlaybackInformation extends StatefulWidget {
  const PlaybackInformation({
    super.key,
    required this.read,
    required this.onPicture,
    required this.onRecovery,
    required this.onClose,
  });
  final Map<String, String> Function() read;
  final VoidCallback onPicture, onRecovery, onClose;
  @override
  State<PlaybackInformation> createState() => _PlaybackInformationState();
}

class _PlaybackInformationState extends State<PlaybackInformation> {
  Timer? _timer;
  late Map<String, String> _info;
  @override
  void initState() {
    super.initState();
    _info = widget.read();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final next = widget.read();
      if (!sameSnapshot(next, _info)) setState(() => _info = next);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '视频与播放信息',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: '关闭',
              onPressed: widget.onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in _info.entries)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.key,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: SelectableText(item.value)),
                            if (item.key.contains('地址') &&
                                item.value.startsWith('http'))
                              IconButton(
                                tooltip: '复制${item.key}',
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(text: item.value),
                                ),
                                icon: const Icon(Icons.copy),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () {
                        widget.onClose();
                        widget.onPicture();
                      },
                      child: const Text('画面设置'),
                    ),
                    TextButton(
                      onPressed: () {
                        widget.onClose();
                        widget.onRecovery();
                      },
                      child: const Text('重试 / 切换播放方式'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
