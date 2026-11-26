import 'dart:async';
import 'package:flutter/material.dart';
import 'api.dart';
import 'catalog_memory.dart';
import 'models.dart';
import 'scroll_to_top.dart';

/// One scroll owner, lazy children and one request per cursor.
class PagedCatalog<T> extends StatefulWidget {
  const PagedCatalog({
    super.key,
    required this.load,
    required this.identity,
    required this.itemBuilder,
    required this.emptyTitle,
    this.people = false,
    this.active = true,
    this.memory,
    this.cacheKey,
    this.header,
    this.toolbar,
    this.listMode = false,
  });
  final Future<CatalogPage<T>> Function(String? cursor) load;
  final String Function(T) identity;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final String emptyTitle;
  final Widget? header;
  final Widget Function(BuildContext, List<T>)? toolbar;
  final bool people, active;
  final bool listMode;
  final CatalogMemory? memory;
  final String? cacheKey;
  @override
  State<PagedCatalog<T>> createState() => _PagedCatalogState<T>();
}

class _PagedCatalogState<T> extends State<PagedCatalog<T>> {
  late final ScrollController _scroll;
  StreamSubscription<String>? _changes;
  bool _hasUpdates = false, _visible = true, _needsRevalidate = false;
  int _session = 0;
  double _offset = 0;
  final _items = <T>[];
  String? _cursor, _error;
  bool _busy = false, _started = false, _more = true;
  int _generation = 0;
  bool _retryReplace = false, _retryBackground = false;

  @override
  void initState() {
    super.initState();
    _session = widget.memory?.generation ?? 0;
    final snapshot = widget.memory?.peek<_CatalogSnapshot<T>>(
      widget.cacheKey ?? '',
    );
    if (snapshot != null) {
      _items.addAll(
        snapshot.items.where(
          (item) =>
              !(widget.memory?.removedVideoIds.contains(
                    widget.identity(item),
                  ) ??
                  false),
        ),
      );
      _cursor = snapshot.cursor;
      _more = snapshot.more;
      _started = true;
      _hasUpdates = snapshot.hasUpdates;
    }
    _offset = snapshot?.offset ?? 0;
    _scroll = ScrollController(initialScrollOffset: _offset);
    _scroll.addListener(_nearEnd);
    if (widget.active && widget.cacheKey != null)
      widget.memory?.pin(widget.cacheKey!);
    _changes = widget.memory?.changes.listen((key) {
      if (!mounted || (key != widget.cacheKey && key != '*')) return;
      if (_session != widget.memory!.generation) {
        _session = widget.memory!.generation;
        _generation++;
        setState(() {
          _items.clear();
          _cursor = null;
          _started = false;
          _busy = false;
          _more = true;
          _error = null;
          _hasUpdates = false;
        });
        return;
      }
      setState(() {
        _items.removeWhere(
          (item) =>
              widget.memory!.removedVideoIds.contains(widget.identity(item)),
        );
        final snapshot = widget.memory!.peek<_CatalogSnapshot<T>>(
          widget.cacheKey!,
        );
        if (snapshot != null) {
          final updated = {
            for (final item in snapshot.items) widget.identity(item): item,
          };
          for (var i = 0; i < _items.length; i++) {
            _items[i] = updated[widget.identity(_items[i])] ?? _items[i];
          }
        }
      });
      if (widget.active && _visible && widget.memory!.stale(key)) {
        _error = null;
        unawaited(_revalidate());
      }
    });
    if (widget.active) unawaited(_started ? _revalidate() : _load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible != _visible && widget.active && widget.cacheKey != null) {
      if (visible) {
        widget.memory?.pin(widget.cacheKey!);
      } else {
        _save();
        widget.memory?.unpin(widget.cacheKey!);
      }
    }
    if (visible && !_visible && widget.active) {
      _error = null;
      unawaited(_started ? _revalidate() : _load());
    }
    _visible = visible;
    if (visible && widget.active) _checkViewport();
  }

  @override
  void didUpdateWidget(covariant PagedCatalog<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active &&
        _visible &&
        widget.cacheKey != null) {
      if (widget.active) {
        widget.memory?.pin(widget.cacheKey!);
      } else {
        _save();
        widget.memory?.unpin(widget.cacheKey!);
      }
    }
    if (widget.active && !oldWidget.active) {
      _checkViewport();
      if (!_started) {
        unawaited(_load());
      } else {
        unawaited(_revalidate());
      }
    }
  }

  void _save({bool loaded = false}) {
    final key = widget.cacheKey;
    if (key == null || !_started || _session != widget.memory?.generation)
      return;
    final offset = _scroll.hasClients ? _scroll.offset : _offset;
    widget.memory?.store(
      key,
      _CatalogSnapshot(
        List<T>.of(_items),
        _cursor,
        _more,
        offset,
        _hasUpdates,
        widget.identity,
      ),
      count: _items.length,
      notify: false,
      touch: loaded,
    );
  }

  Future<CatalogPage<T>> _request(String? cursor) => widget.memory == null
      ? widget.load(cursor)
      : widget.memory!.coalesce(
          '${widget.cacheKey}:$cursor',
          () => widget.load(cursor),
        );

  Future<void> _revalidate() async {
    if (_busy || _error != null) return;
    if (!_needsRevalidate &&
        widget.cacheKey != null &&
        !(widget.memory?.stale(widget.cacheKey!) ?? true))
      return;
    _needsRevalidate = false;
    await _load(background: true);
  }

  void _nearEnd() {
    if (_scroll.hasClients) {
      _offset = _scroll.offset;
    }
    if (widget.active &&
        _visible &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 500 &&
        _error == null) {
      unawaited(_load());
    }
  }

  void _checkViewport() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _nearEnd();
  });

  Future<void> _load({bool replace = false, bool background = false}) async {
    if (_busy || (!replace && !background && !_more)) return;
    final generation = _generation;
    final revision = widget.memory?.revision(widget.cacheKey ?? '') ?? 0;
    setState(() {
      _busy = true;
      _started = true;
      _error = null;
    });
    try {
      final page = await _request(replace || background ? null : _cursor);
      if (!mounted ||
          generation != _generation ||
          (widget.memory != null && widget.memory!.generation != _session))
        return;
      setState(() {
        if (background && _items.isNotEmpty) {
          final oldHead = _items
              .take(page.items.length)
              .map(widget.identity)
              .toList();
          final newHead = page.items.map(widget.identity).toList();
          _hasUpdates =
              oldHead.length != newHead.length ||
              List.generate(
                oldHead.length,
                (i) => oldHead[i] == newHead[i],
              ).contains(false);
          final updated = {
            for (final item in page.items) widget.identity(item): item,
          };
          for (var i = 0; i < _items.length; i++) {
            _items[i] = updated[widget.identity(_items[i])] ?? _items[i];
          }
          if (!_hasUpdates && _items.length <= page.items.length) {
            _cursor = page.nextCursor;
            _more = _cursor != null;
          }
        } else {
          if (replace) {
            _items.clear();
            _hasUpdates = false;
          }
          final known = _items.map(widget.identity).toSet();
          _items.addAll(
            page.items.where(
              (item) =>
                  !(widget.memory?.removedVideoIds.contains(
                        widget.identity(item),
                      ) ??
                      false) &&
                  known.add(widget.identity(item)),
            ),
          );
          _more =
              page.nextCursor != null &&
              page.nextCursor != (replace ? null : _cursor);
          _cursor = page.nextCursor;
        }
      });
      final invalidated =
          revision != (widget.memory?.revision(widget.cacheKey ?? '') ?? 0);
      _save(loaded: true);
      if (invalidated) {
        widget.memory?.markStale(widget.cacheKey!);
        _needsRevalidate = true;
      }
    } catch (error) {
      if (mounted && generation == _generation)
        setState(() {
          _error = '$error';
          _retryReplace = replace;
          _retryBackground = background;
        });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
        _checkViewport();
        if (_needsRevalidate && widget.active && _visible && _error == null)
          unawaited(_revalidate());
      }
    }
  }

  Future<void> _refresh() async {
    _generation++;
    setState(() {
      _busy = false;
      _error = null;
    });
    await _load(replace: true);
  }

  @override
  void dispose() {
    _save();
    if (widget.active && _visible && widget.cacheKey != null)
      widget.memory?.unpin(widget.cacheKey!);
    _changes?.cancel();
    _generation++;
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScrollToTopRegion(
    controller: _scroll,
    active: widget.active && _visible,
    child: Stack(
      children: [
        Positioned.fill(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: CustomScrollView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (widget.header != null)
                  SliverToBoxAdapter(child: widget.header!),
                if (widget.toolbar != null)
                  SliverToBoxAdapter(
                    child: widget.toolbar!(
                      context,
                      List<T>.unmodifiable(_items),
                    ),
                  ),
                if (_hasUpdates)
                  SliverToBoxAdapter(
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('列表有更新，下拉刷新', textAlign: TextAlign.center),
                    ),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 16),
                  sliver: SliverLayoutBuilder(
                    builder: (context, constraints) {
                      if (widget.listMode)
                        return SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) => KeyedSubtree(
                              key: ValueKey(widget.identity(_items[index])),
                              child: widget.itemBuilder(
                                context,
                                _items[index],
                                index,
                              ),
                            ),
                            childCount: _items.length,
                          ),
                        );
                      final width = constraints.crossAxisExtent;
                      final columns = widget.people
                          ? (width >= 900
                                ? 6
                                : width >= 620
                                ? 4
                                : 3)
                          : (width >= 1100
                                ? 4
                                : width >= 720
                                ? 3
                                : 2);
                      final cardWidth = (width - 8 * (columns - 1)) / columns;
                      final font = MediaQuery.textScalerOf(context).scale(14);
                      return SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 15,
                          mainAxisExtent: widget.people
                              ? cardWidth + 11 + font * 3.2
                              : cardWidth * 9 / 16 + 11 + font * 2.72,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => KeyedSubtree(
                            key: ValueKey(widget.identity(_items[index])),
                            child: widget.itemBuilder(
                              context,
                              _items[index],
                              index,
                            ),
                          ),
                          childCount: _items.length,
                          addAutomaticKeepAlives: false,
                        ),
                      );
                    },
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: _busy
                          ? const CircularProgressIndicator()
                          : _error != null
                          ? Column(
                              children: [
                                Text(_items.isEmpty ? _error! : '更新失败，已保留当前内容'),
                                TextButton(
                                  onPressed: () {
                                    setState(() => _error = null);
                                    unawaited(
                                      _load(
                                        replace: _retryReplace,
                                        background: _retryBackground,
                                      ),
                                    );
                                  },
                                  child: const Text('重试'),
                                ),
                              ],
                            )
                          : Text(
                              _items.isEmpty
                                  ? widget.emptyTitle
                                  : !_more
                                  ? '已显示全部'
                                  : '',
                            ),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _CatalogSnapshot<T> implements CatalogItemsSnapshot {
  const _CatalogSnapshot(
    this.items,
    this.cursor,
    this.more,
    this.offset,
    this.hasUpdates,
    this.identity,
  );
  final String Function(T) identity;
  @override
  CatalogItemsSnapshot updateVideo(String id, Object? value) =>
      _CatalogSnapshot<T>(
        [
          for (final item in items)
            if (identity(item) != id || value != null)
              identity(item) == id ? _updated(item, value) : item,
        ],
        cursor,
        more,
        offset,
        hasUpdates,
        identity,
      );
  T _updated(T item, Object? value) {
    if (value is T) return value;
    if (item is VideoRecord && value is Map<String, dynamic>)
      return VideoRecord.fromJson({...item.toJson(), ...value}) as T;
    return item;
  }

  final List<T> items;
  final String? cursor;
  final bool more, hasUpdates;
  final double offset;
}
