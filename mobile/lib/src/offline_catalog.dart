import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path_provider/path_provider.dart';
import 'offline_database.dart';

/// Only approved public metadata is persisted; credentials and signed URLs stay out.
class OfflineCatalog {
  OfflineCatalog(this.database, {this.rootOverride});
  final OfflineDatabase database;
  final Directory? rootOverride;
  Future<void> _writes = Future.value();
  Future<void> _images = Future.value();
  Future<void> get settled async {
    await _writes;
    await _images;
  }

  static const fields = {
    'id',
    'title',
    'display_name',
    'duration_ms',
    'media_type',
    'mime_type',
    'image_format',
    'size_bytes',
    'width',
    'height',
    'codec',
    'source_name',
    'source_mode',
    'thumbnail_url',
    'favorited',
    'favorited_at',
    'progress_ms',
    'completed',
    'last_played_at',
    'description',
    'tags',
    'actors',
    'index_state',
  };
  String namespace(String server) =>
      sha256.convert(utf8.encode('$server|admin')).toString();
  String _imageKey(String url) => sha256.convert(utf8.encode(url)).toString();
  Future<Directory> _root(String scope) async => Directory(
    '${(rootOverride ?? await getApplicationSupportDirectory()).path}/offline_catalog/$scope',
  );

  Future<Map<String, dynamic>?> record(String scope, String id) async {
    final rows = await database
        .customSelect(
          'SELECT payload,saved_at FROM offline_catalog WHERE namespace=? AND video_id=?',
          variables: [Variable(scope), Variable(id)],
        )
        .get();
    if (rows.isEmpty) return null;
    return {
      ...jsonDecode(rows.first.read<String>('payload')) as Map<String, dynamic>,
      'cached_at': rows.first.read<int>('saved_at'),
    };
  }

  Future<List<Map<String, dynamic>>> records(String scope) async => [
    for (final row
        in await database
            .customSelect(
              'SELECT payload,saved_at FROM offline_catalog WHERE namespace=? ORDER BY saved_at DESC LIMIT 5000',
              variables: [Variable(scope)],
            )
            .get())
      {
        ...jsonDecode(row.read<String>('payload')) as Map<String, dynamic>,
        'cached_at': row.read<int>('saved_at'),
      },
  ];

  // Only catalog display fields are retained, including nested list envelopes.
  static const viewFields = {
    ...fields,
    'items',
    'videos',
    'recent',
    'continue',
    'continue_watching',
    'collections',
    'people',
    'unorganized',
    'categories',
    'name',
    'count',
    'total',
    'video_count',
    'face_count',
    'next_cursor',
    'has_more',
    'offset',
    'limit',
    'page',
    'pages',
    'updated_at',
    'group_id',
    'group_name',
    'tag_id',
    'tag_items',
    'color',
    'mask_covers',
    'home_video_columns',
    'display_mode',
    'liked',
    'liked_at',
    'username',
    'nickname',
    'avatar',
    'text',
    'avatar_url',
    'bio',
    'children',
    'kind',
    'parent_id',
    'video_id',
    'video',
    'path',
    'position',
    'cover_video_id',
    'collection_ids',
    'collection_names',
    'index_summary',
  };
  Object? _cleanView(Object? value) {
    if (value is List) return value.take(5000).map(_cleanView).toList();
    if (value is Map)
      return <String, dynamic>{
        for (final entry in value.entries)
          if (viewFields.contains(entry.key) &&
              (!entry.key.toString().endsWith('_url') ||
                  (entry.value is String &&
                      RegExp(
                        r'^/api/v1/(frames/[^/?]+/thumbnail|videos/[^/?]+/cover)(\?v=[a-zA-Z0-9_-]+)?$',
                      ).hasMatch(entry.value))))
            entry.key.toString(): _cleanView(entry.value),
      };
    return value;
  }

  Future<void> saveView(String scope, String key, Object? value) {
    final operation = _writes.then((_) async {
      final payload = jsonEncode(_cleanView(value));
      if (utf8.encode(payload).length > 1024 * 1024) return;
      await database.customStatement(
        'INSERT INTO offline_views(namespace,cache_key,payload,saved_at) VALUES(?,?,?,?) ON CONFLICT(namespace,cache_key) DO UPDATE SET payload=excluded.payload,saved_at=excluded.saved_at',
        [scope, key, payload, DateTime.now().millisecondsSinceEpoch],
      );
      await database.customStatement(
        'DELETE FROM offline_views WHERE rowid IN (SELECT rowid FROM offline_views WHERE namespace=? ORDER BY saved_at DESC LIMIT -1 OFFSET 32)',
        [scope],
      );
    });
    _writes = operation.catchError((Object _) {});
    return operation;
  }

  Future<dynamic> view(String scope, String key) async {
    final row = await database
        .customSelect(
          'SELECT payload FROM offline_views WHERE namespace=? AND cache_key=?',
          variables: [Variable(scope), Variable(key)],
        )
        .getSingleOrNull();
    return row == null ? null : jsonDecode(row.read<String>('payload'));
  }

  Future<void> save(
    String scope,
    Object? response, {
    Future<Uint8List?> Function(String)? thumbnail,
  }) {
    final operation = _writes.then((_) async {
      final records = <Map<String, dynamic>>[];
      void visit(Object? value) {
        if (value is List) {
          for (final item in value) {
            visit(item);
          }
          return;
        }
        if (value is! Map) return;
        if (value['id'] is String &&
            (value['duration_ms'] is num || value['media_type'] == 'image') &&
            (value['title'] != null || value['display_name'] != null)) {
          records.add({
            for (final key in fields)
              if (value.containsKey(key)) key: value[key],
          });
          return;
        }
        for (final key in [
          'items',
          'videos',
          'continue_watching',
          'recent',
          'favorites',
          'recently_added',
          'recommendations',
        ]) {
          visit(value[key]);
        }
      }

      visit(response);
      final images = <String>[];
      for (final item in records.take(100)) {
        final old = await record(scope, '${item['id']}');
        final merged = {
          if (old != null)
            for (final key in fields)
              if (old.containsKey(key)) key: old[key],
          ...item,
        };
        final url = merged['thumbnail_url'];
        if (url is! String ||
            !RegExp(
              r'^/api/v1/(frames/[^/?]+/thumbnail|videos/[^/?]+/cover)(\?v=[a-zA-Z0-9_-]+)?$',
            ).hasMatch(url)) {
          merged.remove('thumbnail_url');
        }
        final encoded = jsonEncode(merged);
        if (encoded.length > 65536) continue;
        await database.customStatement(
          'INSERT INTO offline_catalog(namespace,video_id,payload,saved_at) VALUES(?,?,?,?) ON CONFLICT(namespace,video_id) DO UPDATE SET payload=excluded.payload,saved_at=excluded.saved_at',
          [scope, item['id'], encoded, DateTime.now().millisecondsSinceEpoch],
        );
        if (thumbnail != null && merged['thumbnail_url'] is String)
          images.add(merged['thumbnail_url'] as String);
      }
      Future<void> cacheImage(String url) async {
        try {
          if (await image(scope, url) != null) return;
          final bytes = await thumbnail!(url);
          if (bytes == null || bytes.length > 512 * 1024) return;
          final root = await _root(scope);
          await root.create(recursive: true);
          await File(
            '${root.path}/${_imageKey(url)}.webp',
          ).writeAsBytes(bytes, flush: true);
        } catch (_) {}
      }

      final boundedImages = images.toSet().take(8).toList();
      if (boundedImages.isNotEmpty) {
        _images = _images
            .then((_) async {
              for (var i = 0; i < boundedImages.length; i += 2) {
                await Future.wait(
                  boundedImages.skip(i).take(2).map(cacheImage),
                );
              }
              await _pruneImages(scope);
            })
            .catchError((Object _) {});
      }
      await database.customStatement(
        'DELETE FROM offline_catalog WHERE rowid IN (SELECT rowid FROM offline_catalog WHERE namespace=? ORDER BY saved_at DESC LIMIT -1 OFFSET 5000)',
        [scope],
      );
      // A strict per-namespace metadata and thumbnail budget; downloaded videos are separate.
      final rows = await database
          .customSelect(
            'SELECT rowid,length(payload) AS bytes FROM offline_catalog WHERE namespace=? ORDER BY saved_at DESC',
            variables: [Variable(scope)],
          )
          .get();
      var total = 0;
      for (final row in rows) {
        total += row.read<int>('bytes');
        if (total > 50 * 1024 * 1024)
          await database.customStatement(
            'DELETE FROM offline_catalog WHERE rowid=?',
            [row.read<int>('rowid')],
          );
      }
    });
    _writes = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _pruneImages(String scope) async {
    final root = await _root(scope);
    if (await root.exists()) {
      final files = await root
          .list()
          .where((e) => e is File)
          .cast<File>()
          .toList();
      final stats = <String, FileStat>{};
      for (final file in files) {
        stats[file.path] = await file.stat();
      }
      files.sort(
        (a, b) => stats[b.path]!.modified.compareTo(stats[a.path]!.modified),
      );
      var size = 0;
      for (final file in files) {
        size += stats[file.path]!.size;
        if (size > 256 * 1024 * 1024) await file.delete();
      }
    }
  }

  Future<File?> image(String scope, String url) async {
    final root = await _root(scope);
    final file = File('${root.path}/${_imageKey(url)}.webp');
    return await file.exists() ? file : null;
  }

  Future<void> clear(String scope) async {
    await settled;
    await database.customStatement(
      'DELETE FROM offline_views WHERE namespace=?',
      [scope],
    );
    await database.customStatement(
      'DELETE FROM offline_catalog WHERE namespace=?',
      [scope],
    );
    await database.customStatement(
      'DELETE FROM playback_outbox WHERE namespace=?',
      [scope],
    );
    final root = await _root(scope);
    if (await root.exists()) await root.delete(recursive: true);
  }

  Future<void> queueProgress(
    String scope,
    String id,
    int position,
    bool completed,
  ) async {
    final pending = await database
        .customSelect(
          'SELECT baseline FROM playback_outbox WHERE namespace=? AND video_id=?',
          variables: [Variable(scope), Variable(id)],
        )
        .get();
    final baseline = pending.isNotEmpty
        ? pending.first.readNullable<String>('baseline')
        : (await record(scope, id))?['last_played_at'] as String?;
    final event = base64UrlEncode(
      List<int>.generate(18, (_) => Random.secure().nextInt(256)),
    );
    await database.customStatement(
      'INSERT INTO playback_outbox(namespace,video_id,event_id,baseline,position_ms,completed) VALUES(?,?,?,?,?,?) ON CONFLICT(namespace,video_id) DO UPDATE SET event_id=excluded.event_id,position_ms=excluded.position_ms,completed=excluded.completed',
      [scope, id, event, baseline, position, completed ? 1 : 0],
    );
  }

  Future<Map<String, dynamic>?> progress(String scope, String id) async {
    final rows = await database
        .customSelect(
          'SELECT * FROM playback_outbox WHERE namespace=? AND video_id=?',
          variables: [Variable(scope), Variable(id)],
        )
        .get();
    return rows.isEmpty ? null : rows.first.data;
  }

  Future<List<Map<String, dynamic>>> pending(String scope) async => [
    for (final row
        in await database
            .customSelect(
              'SELECT * FROM playback_outbox WHERE namespace=?',
              variables: [Variable(scope)],
            )
            .get())
      row.data,
  ];
  Future<void> acknowledge(
    String scope,
    Map<String, dynamic> event,
    Map<String, dynamic> result,
  ) async {
    await database.transaction(() async {
      await database.customStatement(
        'DELETE FROM playback_outbox WHERE namespace=? AND video_id=? AND event_id=?',
        [scope, event['video_id'], event['event_id']],
      );
      await database.customStatement(
        'UPDATE playback_outbox SET baseline=? WHERE namespace=? AND video_id=? AND baseline IS ?',
        [result['last_played_at'], scope, event['video_id'], event['baseline']],
      );
      final old = await record(scope, '${event['video_id']}');
      if (old != null)
        await database.customStatement(
          'UPDATE offline_catalog SET payload=? WHERE namespace=? AND video_id=?',
          [
            jsonEncode({...old, ...result}),
            scope,
            event['video_id'],
          ],
        );
    });
  }

  Future<void> discard(
    String scope,
    Map<String, dynamic> event,
  ) => database.customStatement(
    'DELETE FROM playback_outbox WHERE namespace=? AND video_id=? AND event_id=?',
    [scope, event['video_id'], event['event_id']],
  );
}
