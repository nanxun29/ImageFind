import 'dart:async';

/// Small, session-only cache. No media, credentials or responses touch disk.
class CatalogMemory {
  CatalogMemory({
    DateTime Function()? now,
    this.maxQueries = 20,
    this.maxRecords = 5000,
  }) : now = now ?? DateTime.now;
  final DateTime Function() now;
  final int maxQueries, maxRecords;
  static const lifetime = Duration(minutes: 5);
  final _entries = <String, _Entry>{};
  final _changes = StreamController<String>.broadcast();
  Stream<String> get changes => _changes.stream;
  final removedVideoIds = <String>{};
  void updateVideo(String id, Map<String, dynamic> json, Object record) {
    _rewriteVideo(id, json, record);
  }

  Object? _jsonVideo(Object? value, String id, Map<String, dynamic>? json) {
    if (value is List<Map<String, dynamic>>)
      return <Map<String, dynamic>>[
        for (final item in value)
          if (json != null || item['id'] != id)
            _jsonVideo(item, id, json) as Map<String, dynamic>,
      ];
    if (value is List)
      return [
        for (final item in value)
          if (!(json == null && item is Map && item['id'] == id))
            _jsonVideo(item, id, json),
      ];
    if (value is Map<String, dynamic>) {
      if (value['id'] == id && json != null) return {...value, ...json};
      return {
        for (final entry in value.entries)
          entry.key: _jsonVideo(entry.value, id, json),
      };
    }
    return value;
  }

  void _rewriteVideo(String id, Map<String, dynamic>? json, Object? record) {
    for (final key in _entries.keys.toList()) {
      final entry = _entries[key]!;
      if (entry.value is CatalogItemsSnapshot) {
        entry.value = (entry.value as CatalogItemsSnapshot).updateVideo(
          id,
          record,
        );
        _changes.add(key);
      } else if (key.startsWith('videos?') ||
          key.startsWith('collections/') ||
          key.startsWith('home?')) {
        entry.value = _jsonVideo(entry.value, id, json);
        _changes.add(key);
      }
    }
  }

  void removeVideo(String id) {
    removedVideoIds.add(id);
    _rewriteVideo(id, null, null);
    _entries.remove('videos/$id?{}');
    invalidate((key) => !key.startsWith('preferences?'));
  }

  int _generation = 0;
  int get generation => _generation;
  final _loads = <String, Future<Object?>>{};
  Future<T> coalesce<T>(String key, Future<T> Function() load) {
    final existing = _loads[key];
    if (existing != null) return existing.then((value) => value as T);
    final future = Future<T>.sync(load);
    _loads[key] = future;
    return future.whenComplete(() {
      if (identical(_loads[key], future)) _loads.remove(key);
    });
  }

  final _pins = <String, int>{};

  T? peek<T>(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry.value as T?;
  }

  int revision(String key) => _entries[key]?.revision ?? 0;
  void markStale(String key) {
    _entries[key]?.at = null;
  }

  Object? error(String key) => _entries[key]?.error;
  bool stale(String key) =>
      _entries[key]?.at == null ||
      now().difference(_entries[key]!.at!) >= lifetime;
  void pin(String key) => _pins[key] = (_pins[key] ?? 0) + 1;
  void unpin(String key) {
    final count = (_pins[key] ?? 1) - 1;
    if (count <= 0) {
      _pins.remove(key);
    } else {
      _pins[key] = count;
    }
    _trim();
  }

  int get queryCount => _entries.length;
  int get recordCount =>
      _entries.values.fold(0, (sum, entry) => sum + entry.count);
  void store<T>(
    String key,
    T value, {
    int count = 1,
    bool notify = true,
    bool touch = true,
  }) {
    // An oversized response may be displayed, but must not evade cache bounds
    // or trigger a refetch loop through a notification for an absent entry.
    if (count > maxRecords) {
      _entries.remove(key);
      return;
    }
    final entry = _entries.remove(key) ?? _Entry();
    entry.value = value;
    if (touch) entry.at = now();
    entry.count = count;
    entry.error = null;
    _entries[key] = entry;
    _trim();
    if (notify) _changes.add(key);
  }

  void _trim() {
    while (_entries.length > maxQueries || recordCount > maxRecords) {
      final candidates = _entries.keys.where((key) => !_pins.containsKey(key));
      _entries.remove(
        candidates.isEmpty ? _entries.keys.first : candidates.first,
      );
    }
  }

  void invalidate([bool Function(String key)? matches]) {
    for (final key in _entries.keys.toList()) {
      if (matches == null || matches(key)) {
        final entry = _entries[key]!;
        entry.at = null;
        entry.revision++;
        entry.error = null;
        _changes.add(key);
      }
    }
  }

  void clear() {
    _generation++;
    final keys = _entries.keys.toList();
    _entries.clear();
    _loads.clear();
    removedVideoIds.clear();
    _changes.add('*');
    for (final key in keys) {
      _changes.add(key);
    }
  }

  Future<T> read<T>(
    String key,
    Future<T> Function() load, {
    bool force = false,
    int Function(T)? count,
  }) async {
    final cached = peek<T>(key);
    if (!force && cached != null) {
      // A failed background refresh waits for an explicit retry or invalidation.
      if (stale(key) && error(key) == null) {
        unawaited(
          _fetch(
            key,
            load,
            count,
          ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      }
      return cached;
    }
    return _fetch(key, load, count);
  }

  Future<T> _fetch<T>(
    String key,
    Future<T> Function() load,
    int Function(T)? count,
  ) {
    final entry = _entries.putIfAbsent(key, _Entry.new);
    if (entry.pending != null)
      return entry.pending!.then((value) => value as T);
    final generation = _generation;
    final revision = entry.revision;
    final future = Future<T>.sync(load).then(
      (value) {
        if (generation == _generation && identical(_entries[key], entry)) {
          store(key, value, count: count?.call(value) ?? 1);
          if (revision != entry.revision) entry.at = null;
        }
        return value;
      },
      onError: (Object error, StackTrace stack) {
        if (generation == _generation && identical(_entries[key], entry)) {
          entry.error = error;
          _changes.add(key);
        }
        Error.throwWithStackTrace(error, stack);
      },
    );
    entry.pending = future;
    return future.whenComplete(() {
      if (identical(entry.pending, future)) entry.pending = null;
      if (generation == _generation &&
          identical(_entries[key], entry) &&
          revision != entry.revision)
        _changes.add(key);
    });
  }
}

class _Entry {
  Object? value, error;
  DateTime? at;
  Future<Object?>? pending;
  int count = 0, revision = 0;
}

/// Connected/progress notifications are frequent and do not change catalogs.
class CatalogEventRefresh {
  CatalogEventRefresh(this.invalidate);
  final void Function() invalidate;
  Timer? _timer;
  void add(Map<String, dynamic> event) {
    final topic = event['topic'];
    final changesCatalog = topic == 'jobs'
        ? event['action'] == 'finished'
        : {
            'videos',
            'collections',
            'people',
            'tags',
            'tag-groups',
            'actors',
            'sources',
            'catalog',
            'library',
          }.contains(topic);
    if (!changesCatalog) return;
    _timer ??= Timer(const Duration(seconds: 1), () {
      _timer = null;
      invalidate();
    });
  }

  void dispose() => _timer?.cancel();
}

abstract interface class CatalogItemsSnapshot {
  CatalogItemsSnapshot updateVideo(String id, Object? value);
}
