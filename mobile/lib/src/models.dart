import 'dart:convert';

class ServerStatus {
  const ServerStatus({
    required this.configured,
    required this.version,
    required this.accessMode,
    this.serverId,
  });
  final bool configured;
  final String version;
  final String accessMode;
  final String? serverId;

  factory ServerStatus.fromJson(Map<String, dynamic> json) => ServerStatus(
    serverId: json['server_id'] as String?,
    configured: json['configured'] == true,
    version: '${json['version'] ?? ''}',
    accessMode: '${json['access_mode'] ?? 'direct'}',
  );
}

class VideoRecord {
  const VideoRecord({
    required this.id,
    required this.title,
    required this.durationMs,
    this.mediaType = "video",
    this.mimeType = "",
    this.imageFormat = "",
    this.previewUrl,
    this.sizeBytes = 0,
    this.updatedAt = '',
    this.videoBitrate = 0,
    this.containerBitrate = 0,
    this.codec = '',
    this.width = 0,
    this.height = 0,
    this.series = '',
    this.sourceName = '',
    this.sourceMode = '',
    this.thumbnailUrl,
    this.playbackUrl,
    this.downloadUrl,
    this.progressMs = 0,
    this.favorited = false,
    this.favoritedAt,
    this.completed = false,
    this.tags = const [],
    this.collectionNames = const [],
    this.collectionId,
  });

  final String mediaType, mimeType, imageFormat;
  final String? previewUrl;
  bool get isImage => mediaType == "image";
  final String id;
  final String title;
  final String updatedAt;
  final int durationMs;
  final int sizeBytes, videoBitrate, containerBitrate;
  final String codec;
  final int width;
  final int height;
  final String series;
  final String sourceName;
  final String sourceMode;
  final String? thumbnailUrl;
  final String? playbackUrl;
  final String? downloadUrl;
  final int progressMs;
  final bool favorited;
  final String? favoritedAt;
  final bool completed;
  final List<String> tags;
  final List<String> collectionNames;
  final String? collectionId;

  factory VideoRecord.fromJson(Map<String, dynamic> json) {
    final metadata = json['metadata'] is Map
        ? Map<String, dynamic>.from(json['metadata'] as Map)
        : const <String, dynamic>{};
    final rawTags = json['tags'] ?? metadata['tags'];
    return VideoRecord(
      id: '${json['id'] ?? ''}',
      collectionId:
          json['collection_id']?.toString() ??
          (json['collections'] is List &&
                  (json['collections'] as List).isNotEmpty &&
                  (json['collections'] as List).first is Map
              ? ((json['collections'] as List).first as Map)['id']?.toString()
              : null),
      title:
          '${json['title'] ?? metadata['title'] ?? json['display_name'] ?? '未命名视频'}',
      mediaType: '${json['media_type'] ?? 'video'}',
      mimeType: '${json['mime_type'] ?? ''}',
      imageFormat: '${json['image_format'] ?? ''}',
      previewUrl: json['preview_url']?.toString(),
      durationMs: _asInt(json['duration_ms']),
      sizeBytes: _asInt(json['size_bytes']),
      updatedAt: '${json['updated_at'] ?? json['created_at'] ?? ''}',
      videoBitrate: _asInt(json['video_bitrate_bps']),
      containerBitrate: _asInt(json['container_bitrate_bps']),
      codec: '${json['codec'] ?? ''}',
      width: _asInt(json['width']),
      height: _asInt(json['height']),
      series:
          '${json['series'] ?? metadata['series'] ?? json['collection_name'] ?? ''}',
      sourceName: '${json['source_name'] ?? json['source_label'] ?? ''}',
      sourceMode: '${json['source_mode'] ?? ''}',
      thumbnailUrl: json['thumbnail_url']?.toString(),
      playbackUrl: json['playback_url']?.toString(),
      downloadUrl: json['download_url']?.toString(),
      progressMs: _asInt(json['progress_ms']),
      favorited:
          json['favorited'] == true ||
          json['favorited'] == 1 ||
          json['favorite'] == true ||
          json['favorite'] == 1,
      favoritedAt: json['favorited_at']?.toString(),
      completed: json['completed'] == true || json['completed'] == 1,
      collectionNames: json['collections'] is List
          ? (json['collections'] as List)
                .whereType<Map>()
                .map((e) => '${e["name"] ?? ""}')
                .where((name) => name.isNotEmpty)
                .toList()
          : const [],
      tags: rawTags is List
          ? rawTags
                .map((e) => e is Map ? '${e['name'] ?? ''}' : '$e')
                .where((e) => e.isNotEmpty)
                .toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'media_type': mediaType,
    'mime_type': mimeType,
    'image_format': imageFormat,
    'preview_url': previewUrl,
    'duration_ms': isImage ? null : durationMs,
    'size_bytes': sizeBytes,
    'updated_at': updatedAt,
    'video_bitrate_bps': videoBitrate,
    'container_bitrate_bps': containerBitrate,
    'codec': codec,
    'width': width,
    'height': height,
    'series': series,
    'source_name': sourceName,
    'source_mode': sourceMode,
    'collection_id': collectionId,
    'thumbnail_url': thumbnailUrl,
    'playback_url': playbackUrl,
    'download_url': downloadUrl,
    'progress_ms': progressMs,
    'favorited': favorited,
    'favorited_at': favoritedAt,
    'completed': completed,
    'tags': tags,
    'collections': collectionNames.map((name) => {'name': name}).toList(),
  };

  String get durationLabel => formatDuration(durationMs);
  String get resolutionLabel => width >= 3840
      ? '4K'
      : width >= 1920
      ? '1080p'
      : width > 0
      ? '${width}p'
      : '未知画质';

  VideoRecord copyWith({bool? favorited, int? progressMs, bool? completed}) =>
      VideoRecord(
        id: id,
        title: title,
        mediaType: mediaType,
        mimeType: mimeType,
        imageFormat: imageFormat,
        previewUrl: previewUrl,
        durationMs: durationMs,
        sizeBytes: sizeBytes,
        videoBitrate: videoBitrate,
        containerBitrate: containerBitrate,
        codec: codec,
        width: width,
        height: height,
        series: series,
        sourceName: sourceName,
        sourceMode: sourceMode,
        thumbnailUrl: thumbnailUrl,
        playbackUrl: playbackUrl,
        downloadUrl: downloadUrl,
        progressMs: progressMs ?? this.progressMs,
        favorited: favorited ?? this.favorited,
        favoritedAt: favorited == false ? null : favoritedAt,
        completed: completed ?? this.completed,
        tags: tags,
        collectionNames: collectionNames,
        collectionId: collectionId,
      );
}

class CollectionRecord {
  const CollectionRecord({
    required this.id,
    required this.name,
    this.description = '',
    this.videoCount = 0,
    this.thumbnailUrl,
    this.createdAt = '',
    this.updatedAt = '',
  });
  final String id;
  final String name;
  final String description;
  final int videoCount;
  final String? thumbnailUrl;
  final String createdAt, updatedAt;
  factory CollectionRecord.fromJson(Map<String, dynamic> json) =>
      CollectionRecord(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? '未命名合集'}',
        description: '${json['description'] ?? ''}',
        videoCount: _asInt(json['video_count']),
        thumbnailUrl: json['thumbnail_url']?.toString(),
        createdAt: '${json['created_at'] ?? ''}',
        updatedAt: '${json['updated_at'] ?? ''}',
      );
}

class PersonRecord {
  const PersonRecord({
    required this.id,
    required this.name,
    this.faceCount = 0,
    this.isNamed = false,
    this.thumbnailUrl,
  });
  final String id;
  final String name;
  final int faceCount;
  final bool isNamed;
  final String? thumbnailUrl;
  factory PersonRecord.fromJson(Map<String, dynamic> json) => PersonRecord(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? '待命名人物'}',
    faceCount: _asInt(json['face_count'] ?? json['video_count']),
    isNamed: json['is_named'] == true,
    thumbnailUrl: json['thumbnail_url']?.toString(),
  );
}

class SearchHit {
  const SearchHit({
    required this.video,
    required this.positionMs,
    required this.evidence,
    required this.kind,
    this.thumbnailUrl,
  });
  final VideoRecord video;
  final int positionMs;
  final String evidence;
  final String kind;
  final String? thumbnailUrl;

  factory SearchHit.fromJson(Map<String, dynamic> json) {
    final nestedVideo = json['video'] is Map
        ? Map<String, dynamic>.from(json['video'] as Map)
        : const <String, dynamic>{};
    final videoId = nestedVideo['id']?.toString().trim();
    final videoJson = {
      ...json,
      ...nestedVideo,
      'id': videoId != null && videoId.isNotEmpty
          ? videoId
          : json['video_id'] ?? json['id'],
    };
    return SearchHit(
      video: VideoRecord.fromJson(videoJson),
      positionMs: _asInt(
        json['timestamp_ms'] ?? json['position_ms'] ?? json['start_ms'],
      ),
      evidence:
          '${json['evidence'] ?? json['text'] ?? json['raw_text'] ?? json['matched_text'] ?? ''}',
      kind:
          '${json['recognition_type'] ?? json['kind'] ?? json['match_type'] ?? 'metadata'}',
      thumbnailUrl:
          (json['preview_url'] ??
                  json['thumbnail_url'] ??
                  videoJson['preview_url'] ??
                  videoJson['thumbnail_url'])
              ?.toString(),
    );
  }
}

class MarkerRecord {
  const MarkerRecord({
    required this.id,
    required this.positionMs,
    required this.title,
  });
  final String id;
  final int positionMs;
  final String title;
  factory MarkerRecord.fromJson(Map<String, dynamic> json) => MarkerRecord(
    id: '${json['id'] ?? ''}',
    positionMs: _asInt(json['position_ms']),
    title: '${json['title'] ?? '收藏时刻'}',
  );
}

class HomeFeed {
  const HomeFeed({
    this.recent = const [],
    this.continueWatching = const [],
    this.collections = const [],
    this.people = const [],
    this.unorganized = const [],
  });
  final List<VideoRecord> recent;
  final List<VideoRecord> continueWatching;
  final List<CollectionRecord> collections;
  final List<PersonRecord> people;
  final List<VideoRecord> unorganized;

  factory HomeFeed.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> items(dynamic value) {
      final raw = value is Map ? value['items'] : value;
      return raw is List
          ? raw
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : const [];
    }

    return HomeFeed(
      recent: items(json['recent']).map(VideoRecord.fromJson).toList(),
      continueWatching: items(
        json['continue_watching'] ?? json['continue'],
      ).map(VideoRecord.fromJson).where((item) => !item.isImage).toList(),
      collections: items(
        json['collections'],
      ).map(CollectionRecord.fromJson).toList(),
      people: items(json['people']).map(PersonRecord.fromJson).toList(),
      unorganized: items(
        json['unorganized'],
      ).map(VideoRecord.fromJson).toList(),
    );
  }
}

int _asInt(dynamic value) => value is int
    ? value
    : value is num
    ? value.round()
    : int.tryParse('$value') ?? 0;

String formatDuration(int milliseconds) {
  final total = (milliseconds / 1000).floor().clamp(0, 359999);
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  if (hours > 0)
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

Map<String, dynamic> asJsonMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  if (value is String && value.isNotEmpty)
    return Map<String, dynamic>.from(jsonDecode(value) as Map);
  return <String, dynamic>{};
}

List<Map<String, dynamic>> asJsonList(dynamic value) {
  final raw = value is Map && value['items'] is List ? value['items'] : value;
  return raw is List
      ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : const [];
}

/// The visible list and its order travel with the player through next actions.
class PlaybackListEntry {
  PlaybackListEntry(
    this.video,
    List<VideoRecord> videos, {
    this.origin = 'list',
    Map<String, String> localSources = const {},
  }) : videos = List.unmodifiable(videos),
       localSources = Map.unmodifiable(localSources);
  final VideoRecord video;
  final List<VideoRecord> videos;
  final String origin;
  final Map<String, String> localSources;
}
