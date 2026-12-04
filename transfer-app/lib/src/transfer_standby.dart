import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'transfer_progress.dart';

/// A temporary foreground display mode; it does not change transfer policy.
class TransferStandby extends StatefulWidget {
  const TransferStandby({super.key, required this.snapshot});
  final ValueListenable<Map<String, dynamic>> snapshot;

  @override
  State<TransferStandby> createState() => _TransferStandbyState();
}

class _TransferStandbyState extends State<TransferStandby> {
  static const channel = MethodChannel('imagefind/transfer_awake');
  Timer? ticker, hintTimer;
  int seconds = 0;
  bool hint = true, ready = false;
  int updatedAtSecond = 0;
  static const positions = [
    Alignment(-.65, -.65),
    Alignment(.65, .55),
    Alignment(-.55, .65),
    Alignment(.55, -.55),
    Alignment(0, 0),
  ];

  @override
  void initState() {
    super.initState();
    widget.snapshot.addListener(onSnapshot);
    unawaited(enter());
    showHint();
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => seconds++);
    });
  }

  Future<void> enter() async {
    try {
      await channel.invokeMethod<void>('enterProtection');
      if (mounted) setState(() => ready = true);
    } catch (_) {
      if (!mounted) return;
      Navigator.of(context).pop(false);
    }
  }

  void onSnapshot() {
    updatedAtSecond = seconds;
    if (mounted) setState(() {});
  }

  void showHint() {
    hintTimer?.cancel();
    if (mounted) setState(() => hint = true);
    hintTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => hint = false);
    });
  }

  @override
  void dispose() {
    widget.snapshot.removeListener(onSnapshot);
    ticker?.cancel();
    hintTimer?.cancel();
    // Also restored by the owner after route removal, including failed entry.
    unawaited(channel.invokeMethod<void>('exitProtection').catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.snapshot.value;
    final total = Map<String, dynamic>.from(
      snap['totalProgress'] as Map? ?? {},
    );
    final count = (total['count'] as num? ?? 0).toInt();
    final pending = (total['pending'] as num? ?? 0).toInt();
    final failed = (total['failed'] as num? ?? 0).toInt();
    final statuses = (total['statusCounts'] as Map? ?? {}).keys.toSet();
    final active = (snap['active'] as num? ?? 0) > 0;
    final state = count == 0
        ? '暂无传输任务'
        : pending == 0
        ? '传输完成'
        : active
        ? null
        : statuses.contains('offline')
        ? '等待联网'
        : statuses.contains('waiting_wifi')
        ? '等待 Wi-Fi'
        : statuses.contains('login_required')
        ? '等待登录'
        : failed > 0
        ? '$failed 个文件失败'
        : statuses.contains('paused')
        ? '已暂停'
        : '等待传输';
    String rate(String kind) {
      final summary = snap['${kind}Progress'] as Map? ?? {};
      final speed = seconds - updatedAtSecond >= 3
          ? 0
          : summary['bytesPerSecond'] as num? ?? 0;
      return '${formatTransferSize(speed)}/s';
    }

    final progress = count == 0
        ? null
        : total['indeterminate'] == true
        ? '进度未知'
        : '${total['percent'] ?? 0}%';
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: showHint,
        onDoubleTap: () => Navigator.of(context).pop(true),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Align(
              alignment: positions[(seconds ~/ 30) % positions.length],
              child: Semantics(
                label: '黑屏挂机，双击退出',
                onTap: () => Navigator.of(context).pop(true),
                child: SingleChildScrollView(
                  child: DefaultTextStyle(
                    style: const TextStyle(
                      color: Color(0xff777777),
                      fontSize: 16,
                      height: 1.6,
                    ),
                    textAlign: TextAlign.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!ready)
                          const Text('正在进入')
                        else ...[
                          Text('上传 ${rate('upload')}'),
                          Text('下载 ${rate('download')}'),
                          if (count > 0) Text('剩余 $pending 个文件 · $progress'),
                          if (state != null) Text(state),
                        ],
                        if (hint) const Text('双击退出'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
