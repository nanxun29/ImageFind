import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'api.dart';
import 'state.dart';

class ServerDownloadsState {
  const ServerDownloadsState({
    this.items = const [],
    this.loading = false,
    this.error,
  });
  final List<Map<String, dynamic>> items;
  final bool loading;
  final String? error;
}

class ServerDownloadsController extends StateNotifier<ServerDownloadsState> {
  ServerDownloadsController(this.load) : super(const ServerDownloadsState());
  final Future<List<Map<String, dynamic>>> Function() load;
  Future<void>? _pending;
  DateTime? _updated;
  Timer? _timer;
  int _generation = 0;
  Future<void> refresh({bool force = false}) {
    if (_pending != null) return _pending!;
    if (!force &&
        _updated != null &&
        DateTime.now().difference(_updated!) < const Duration(seconds: 15))
      return Future.value();
    late Future<void> pending;
    pending = _refresh().whenComplete(() {
      if (identical(_pending, pending)) _pending = null;
    });
    return _pending = pending;
  }

  void reset() {
    _generation++;
    _pending = null;
    _updated = null;
    _timer?.cancel();
    state = const ServerDownloadsState();
  }

  Future<void> _refresh() async {
    final generation = _generation;
    state = ServerDownloadsState(items: state.items, loading: true);
    try {
      final items = await load();
      if (!mounted || generation != _generation) return;
      _updated = DateTime.now();
      state = ServerDownloadsState(items: items);
      _timer?.cancel();
      if (items.any(
        (item) => !{
          'completed',
          'failed',
          'cancelled',
          'error',
        }.contains(item['status']),
      )) {
        _timer = Timer(const Duration(seconds: 8), () => refresh(force: true));
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        _timer?.cancel();
        _timer = Timer(const Duration(seconds: 8), () => refresh(force: true));
        state = ServerDownloadsState(
          items: state.items,
          error: error is ApiException ? error.message : '$error',
        );
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final serverDownloadsProvider =
    StateNotifierProvider<ServerDownloadsController, ServerDownloadsState>((
      ref,
    ) {
      final stage = ref.watch(
        sessionProvider.select((session) => session.stage),
      );
      final api = ref.watch(apiProvider);
      final controller = ServerDownloadsController(() async {
        if (stage != SessionStage.authenticated) return [];
        final result = await api.getDynamic('downloads');
        return (result as List)
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
      });
      ref.listen<int>(eventRevisionProvider, (_, _) {
        if (stage == SessionStage.authenticated)
          unawaited(controller.refresh(force: true));
      });
      final cleared = api.catalogMemory.changes
          .where((key) => key == '*')
          .listen((_) {
            if (controller.mounted) controller.reset();
          });
      ref.onDispose(() => unawaited(cleared.cancel()));
      if (stage == SessionStage.authenticated) {
        Future.microtask(() {
          if (controller.mounted) unawaited(controller.refresh());
        });
      }
      return controller;
    });
