import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SharedVideoInbox extends StatefulWidget {
  const SharedVideoInbox({
    super.key,
    required this.child,
    required this.onImport,
  });
  final Widget child;
  final Future<void> Function(List<Map<String, dynamic>>) onImport;
  @override
  State<SharedVideoInbox> createState() => _SharedVideoInboxState();
}

class _SharedVideoInboxState extends State<SharedVideoInbox> {
  Timer? timer;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 2), (_) => poll());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> poll() async {
    if (busy ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      return;
    busy = true;
    bool received = false;
    try {
      final raw = await const MethodChannel(
        'imagefind/saf',
      ).invokeListMethod<dynamic>('takeSharedVideos');
      if (!mounted || raw == null || raw.isEmpty) return;
      received = true;
      final rows = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (rows.first['error'] != null)
        throw StateError('${rows.first['error']}');
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('导入 ${rows.length} 个分享视频'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Text(rows.map((e) => e['name']).join('\n')),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('选择上传位置'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) await widget.onImport(rows);
    } on MissingPluginException {
      timer?.cancel();
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (received && mounted) {
        try {
          await const MethodChannel(
            'imagefind/saf',
          ).invokeMethod<void>('ackSharedVideos');
        } catch (_) {
          /* The persisted inbox is offered again after a failed acknowledgement. */
        }
      }
      busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
