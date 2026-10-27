import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class TransferAwakeTile extends StatefulWidget {
  const TransferAwakeTile({super.key});
  @override
  State<TransferAwakeTile> createState() => _TransferAwakeTileState();
}

class _TransferAwakeTileState extends State<TransferAwakeTile> {
  static const channel = MethodChannel('imagefind/transfer_awake');
  bool enabled = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await channel.invokeMethod<bool>('get');
      if (mounted) setState(() => enabled = value == true);
    } on MissingPluginException {
      /* Unsupported host. */
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
    title: const Text('传输时保持屏幕常亮'),
    subtitle: const Text('仅前台执行任务时生效，暂停或完成后恢复'),
    value: enabled,
    onChanged: (value) async {
      try {
        await channel.invokeMethod<void>('set', value);
        if (mounted) setState(() => enabled = value);
      } catch (_) {
        if (context.mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法保存设置，请重试')));
      }
    },
  );
}
