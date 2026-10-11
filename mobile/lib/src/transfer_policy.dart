import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state.dart';
import 'transfer_host.dart';
import 'widgets.dart';

class TransferNetworkPolicy extends ConsumerStatefulWidget {
  const TransferNetworkPolicy({super.key, this.kind, this.taskKey});
  final String? kind, taskKey;
  @override
  ConsumerState<TransferNetworkPolicy> createState() =>
      _TransferNetworkPolicyState();
}

class _TransferNetworkPolicyState extends ConsumerState<TransferNetworkPolicy> {
  bool? _allowed;
  bool _busy = false;
  String? _server;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final host = AndroidTransferHost.instance;
    await host.initialize();
    var allowed = host.defaultCellular;
    if (widget.taskKey != null) {
      final context = await ref
          .read(offlineDatabaseProvider)
          .transferContext(widget.kind!, widget.taskKey!);
      allowed = context?['cellular'] == 1;
      _server = context?['server'] as String?;
    }
    if (mounted) setState(() => _allowed = allowed);
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SwitchListTile.adaptive(
        title: Text(widget.taskKey == null ? '默认允许移动数据' : '本任务允许移动数据'),
        subtitle: Text(
          widget.taskKey == null
              ? '关闭时新任务仅使用 Wi-Fi；现有任务保持原策略'
              : '关闭后等待 Wi-Fi，可能产生的流量费用由运营商计费',
        ),
        value: _allowed ?? false,
        onChanged: _allowed == null || _busy
            ? null
            : (value) async {
                setState(() => _busy = true);
                try {
                  final host = AndroidTransferHost.instance;
                  if (widget.taskKey == null)
                    await host.setDefaultCellular(value);
                  else {
                    await host.command(
                      'allowCellular',
                      kind: widget.kind,
                      key: widget.taskKey,
                      extra: {'allowed': value},
                    );
                    await host.schedule();
                  }
                  if (mounted) setState(() => _allowed = value);
                } catch (error) {
                  if (context.mounted)
                    showMessage(context, '$error', error: true);
                } finally {
                  if (mounted) setState(() => _busy = false);
                }
              },
      ),
      if (widget.taskKey != null && _allowed != null)
        StreamBuilder<Map<String, dynamic>>(
          stream: AndroidTransferHost.instance.changes.stream,
          initialData: AndroidTransferHost.instance.snapshot,
          builder: (context, event) {
            final groups = event.data?['scheduler'] as Map?;
            final record = groups?[_allowed! ? 'cellular' : 'wifi'] as Map?;
            if (record == null) return const SizedBox.shrink();
            String time(String key) {
              final value = record[key];
              return value is num && value > 0
                  ? DateTime.fromMillisecondsSinceEpoch(
                      value.toInt(),
                    ).toLocal().toString()
                  : '尚无记录';
            }

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: SelectableText(
                [
                  '后台调度（同网络策略任务共用）：${record['detail'] ?? record['state']}',
                  '系统返回：${record['result'] ?? '尚未提交'}',
                  '最近提交：${time('requestedAt')}',
                  '最近启动：${time('startedAt')}',
                  '最近停止：${time('stoppedAt')}',
                  if ('${record['stopReason'] ?? ''}'.isNotEmpty)
                    '停止原因：${record['stopReason']}',
                ].join('\n'),
              ),
            );
          },
        ),
      if (_server != null)
        Padding(
          padding: const EdgeInsets.all(16),
          child: SelectableText('任务服务器：$_server'),
        ),
    ],
  );
}
