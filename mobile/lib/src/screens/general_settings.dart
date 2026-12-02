import '../playback_preparation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../playback_preferences.dart';
import '../state.dart';
import '../transfer_awake.dart';
import '../transfer_policy.dart';
import '../widgets.dart';

class GeneralSettingsScreen extends ConsumerWidget {
  const GeneralSettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final values = ref.watch(playbackPreferencesProvider);
    final preferences = ref.read(playbackPreferencesProvider.notifier);
    Widget choice(
      String title,
      IconData icon,
      String key,
      Map<dynamic, String> options,
    ) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: DropdownButton<dynamic>(
        value: options.containsKey(values[key])
            ? values[key]
            : options.keys.first,
        underline: const SizedBox.shrink(),
        items: options.entries
            .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
            .toList(),
        onChanged: (v) => preferences.set(key, v),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('通用设置')),
      body: ListView(
        children: [
          const SectionHeading(title: '外观与隐私'),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('外观'),
            trailing: DropdownButton<ThemeMode>(
              value: ref.watch(themeModeProvider),
              underline: const SizedBox.shrink(),
              items: const [
                DropdownMenuItem(value: ThemeMode.system, child: Text('跟随系统')),
                DropdownMenuItem(value: ThemeMode.light, child: Text('浅色')),
                DropdownMenuItem(value: ThemeMode.dark, child: Text('深色')),
              ],
              onChanged: (v) {
                if (v != null) ref.read(themeModeProvider.notifier).set(v);
              },
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.visibility_off_outlined),
            title: const Text('隐私遮罩'),
            value: ref.watch(maskCoversProvider).valueOrNull ?? false,
            onChanged: (v) async {
              try {
                await ref.read(apiProvider).updatePreferences({
                  'mask_covers': v,
                });
                ref.invalidate(maskCoversProvider);
              } catch (_) {
                if (context.mounted)
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('隐私遮罩未更新，请检查连接后重试')),
                  );
              }
            },
          ),
          const SectionHeading(title: '播放'),
          SwitchListTile(
            secondary: const Icon(Icons.playlist_play),
            title: const Text('自动连播'),
            value: values['autoplay'] == true,
            onChanged: (v) => preferences.set('autoplay', v),
          ),
          choice('预加载网络', Icons.network_check, 'network', {
            'off': '关闭',
            'wifi': '仅 Wi-Fi',
            'all': '所有网络',
          }),
          choice('预加载范围', Icons.downloading_outlined, 'preload', {
            'address': '仅准备地址',
            'opening': '下一集开头',
            'full': '整集',
          }),
          SwitchListTile(
            secondary: const Icon(Icons.phonelink_lock),
            title: const Text('后台继续预加载'),
            value: values['background'] == true,
            onChanged: (v) => preferences.set('background', v),
          ),
          choice('临时缓存容量', Icons.storage_outlined, 'cacheMiB', {
            512: '512 MiB',
            2048: '2 GiB',
            8192: '8 GiB',
          }),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('清理播放临时缓存'),
            onTap: () async {
              await PlaybackPreparation.clear();
              if (context.mounted)
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('播放临时缓存已清理')));
            },
          ),
          const SectionHeading(title: '传输'),
          const TransferNetworkPolicy(),
          const TransferAwakeTile(),
        ],
      ),
    );
  }
}
