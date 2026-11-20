import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'api.dart';
import 'state.dart';

final recentSearchesProvider =
    StateNotifierProvider.autoDispose<
      RecentSearches,
      AsyncValue<List<Map<String, dynamic>>>
    >((ref) {
      return RecentSearches(ref.watch(apiProvider));
    });

bool searchTaskActive(Map<String, dynamic> task) =>
    task['status'] == 'queued' || task['status'] == 'running';

class RecentSearches
    extends StateNotifier<AsyncValue<List<Map<String, dynamic>>>> {
  RecentSearches(this.api) : super(const AsyncLoading());

  final ImageFindApi api;
  bool _loading = false;
  bool _refreshAgain = false;

  void submitted(String id, String label) {
    if (!mounted) return;
    final existing = state.asData?.value ?? const <Map<String, dynamic>>[];
    state = AsyncData([
      {'id': id, 'label': label, 'status': 'queued'},
      ...existing.where((row) => row['id'] != id),
    ]);
  }

  Future<void> refresh() async {
    if (!mounted) return;
    if (_loading) {
      _refreshAgain = true;
      return;
    }
    _loading = true;
    try {
      final rows = await api.getList('search-tasks');
      if (mounted) state = AsyncData(rows);
    } catch (error, stack) {
      if (mounted) state = AsyncError(error, stack);
    } finally {
      _loading = false;
      if (_refreshAgain) {
        _refreshAgain = false;
        unawaited(refresh());
      }
    }
  }
}

class SearchTaskMonitor extends ConsumerStatefulWidget {
  const SearchTaskMonitor({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<SearchTaskMonitor> createState() => _SearchTaskMonitorState();
}

class _SearchTaskMonitorState extends ConsumerState<SearchTaskMonitor> {
  Timer? _poll;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  bool _hasActive = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        _poll?.cancel();
        _poll = null;
        if (_foreground)
          unawaited(ref.read(recentSearchesProvider.notifier).refresh());
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted)
        unawaited(ref.read(recentSearchesProvider.notifier).refresh());
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(recentSearchesProvider, (before, after) {
      final rows = after.asData?.value;
      if (rows != null) _hasActive = rows.any(searchTaskActive);
      if (_foreground && _hasActive) {
        _poll ??= Timer.periodic(const Duration(seconds: 4), (_) {
          unawaited(ref.read(recentSearchesProvider.notifier).refresh());
        });
      } else {
        _poll?.cancel();
        _poll = null;
      }
      if (!_foreground || rows == null) return;
      final running = before?.asData?.value
          .where(searchTaskActive)
          .map((row) => row['id'])
          .toSet();
      if (running == null ||
          !rows.any(
            (row) =>
                row['status'] == 'completed' && running.contains(row['id']),
          )) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: const Text('搜索已完成'),
          action: SnackBarAction(
            label: '近期搜索',
            onPressed: () => showRecentSearches(context),
          ),
        ),
      );
    });
    return widget.child;
  }
}

Future<void> showRecentSearches(BuildContext context) async {
  unawaited(
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(recentSearchesProvider.notifier).refresh(),
  );
  final id = await showDialog<String>(
    context: context,
    builder: (context) => Consumer(
      builder: (context, ref, _) {
        final searches = ref.watch(recentSearchesProvider);
        return AlertDialog(
          title: const Text('近期搜索'),
          content: SizedBox(
            width: 440,
            child: searches.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => TextButton(
                onPressed: ref.read(recentSearchesProvider.notifier).refresh,
                child: const Text('加载失败，重试'),
              ),
              data: (rows) => rows.isEmpty
                  ? const Text('暂无近期搜索')
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        final id = row['id'] as String;
                        final status = row['status'];
                        final completed = status == 'completed';
                        return ListTile(
                          title: Text(row['label'] as String? ?? ''),
                          subtitle: Text(switch (status) {
                            'queued' => '排队中',
                            'running' => '搜索中',
                            'completed' => '已完成 · 查看结果',
                            'cancelled' => '已取消',
                            _ => '失败',
                          }),
                          onTap: completed
                              ? () => Navigator.pop(context, id)
                              : null,
                          trailing: searchTaskActive(row)
                              ? TextButton(
                                  onPressed: () async {
                                    try {
                                      await ref
                                          .read(apiProvider)
                                          .postMap('search-tasks/$id/cancel');
                                      if (context.mounted)
                                        await ref
                                            .read(
                                              recentSearchesProvider.notifier,
                                            )
                                            .refresh();
                                    } catch (_) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.maybeOf(
                                          context,
                                        )?.showSnackBar(
                                          const SnackBar(
                                            content: Text('无法取消，请重试'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                  child: const Text('取消'),
                                )
                              : null,
                        );
                      },
                    ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
  if (id != null && context.mounted) {
    context.go(Uri(path: '/search', queryParameters: {'task': id}).toString());
  }
}
