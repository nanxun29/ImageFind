import 'package:flutter/material.dart';

final appScrollToTop = ScrollToTopRequests();

class ScrollToTopRequests extends ChangeNotifier {
  void request() => notifyListeners();
}

/// Each root page owns a primary controller; paged views supply their own.
/// Retained inactive branches and home subchannels ignore requests.
class ScrollToTopRegion extends StatefulWidget {
  const ScrollToTopRegion({
    super.key,
    required this.child,
    this.controller,
    this.active = true,
  });
  final Widget child;
  final ScrollController? controller;
  final bool active;
  @override
  State<ScrollToTopRegion> createState() => _ScrollToTopRegionState();
}

class _ScrollToTopRegionState extends State<ScrollToTopRegion> {
  late final ScrollController owned = ScrollController();
  late final ScrollToTopRequests requests;
  @override
  void initState() {
    super.initState();
    requests = appScrollToTop;
    requests.addListener(_top);
  }

  void _top() {
    if (!widget.active || !TickerMode.valuesOf(context).enabled) return;
    final controller = widget.controller ?? owned;
    for (final position in controller.positions) {
      position.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    requests.removeListener(_top);
    owned.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.controller != null
      ? widget.child
      : PrimaryScrollController(controller: owned, child: widget.child);
}
