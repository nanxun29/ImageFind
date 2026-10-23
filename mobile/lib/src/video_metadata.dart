import 'models.dart';

class VideoMetadataRecord {
  VideoMetadataRecord.fromJson(Map<String, dynamic> json)
    : fields = {
        for (final key in limits.keys)
          key:
              '${(json['metadata'] is Map ? json['metadata'][key] : json[key]) ?? ''}',
      },
      actors = (json['actors'] as List? ?? const []).map((e) => '$e').toList(),
      tagIds = (json['tag_items'] as List? ?? const [])
          .whereType<Map>()
          .map((tag) => '${tag['id']}')
          .toSet();
  static const limits = {
    'title': 500,
    'catalog_code': 100,
    'studio': 200,
    'series': 200,
    'release_date': 20,
    'description': 5000,
  };
  final Map<String, String> fields;
  final List<String> actors;
  final Set<String> tagIds;

  Map<String, dynamic> changes(Map<String, String> draft, Set<String> tags) => {
    for (final entry in draft.entries)
      if (entry.value.trim() != fields[entry.key])
        entry.key: entry.value.trim(),
    if (tags.length != tagIds.length || !tags.containsAll(tagIds))
      'tag_ids': tags.toList(),
  };
}

class CatalogTag {
  CatalogTag.fromJson(Map<String, dynamic> json)
    : id = '${json['id']}',
      name = '${json['name'] ?? ''}';
  final String id, name;
}

class CatalogTagGroup {
  CatalogTagGroup.fromJson(Map<String, dynamic> json)
    : id = '${json['id']}',
      name = '${json['name'] ?? ''}',
      single = json['selection_mode'] == 'single',
      tags = asJsonList(json['tags']).map(CatalogTag.fromJson).toList();
  final String id, name;
  final bool single;
  final List<CatalogTag> tags;
}
