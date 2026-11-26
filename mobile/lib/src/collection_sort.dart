import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class CollectionSort {
  const CollectionSort([this.field = 'default', this.descending = false]);
  final String field;
  final bool descending;
  String get label => switch (field) {
    'name' => '名称',
    'added' => '加入时间',
    'updated' => '更新时间',
    _ => '默认顺序',
  };
  Map<String, dynamic> get query => {'sort': field, 'descending': descending};
  String get encoded => jsonEncode(query);
  static CollectionSort? decode(String? value) {
    if (value == null) return null;
    try {
      final data = jsonDecode(value);
      final field = data['sort'];
      if (!['default', 'name', 'added', 'updated'].contains(field)) return null;
      return CollectionSort(field, data['descending'] == true);
    } catch (_) {
      return null;
    }
  }
}

/// Display preferences only. Server organization and sibling positions are untouched.
class CollectionSortStore {
  CollectionSortStore(this.preferences, String server, String account)
    : prefix =
          'collection-sort-v1:${Uri.encodeComponent(server)}:${Uri.encodeComponent(account)}:';
  final SharedPreferences preferences;
  final String prefix;
  CollectionSort? own(String key) =>
      CollectionSort.decode(preferences.getString('$prefix$key'));
  CollectionSort effective(Iterable<String> chain) {
    var result = const CollectionSort();
    for (final key in ['list', ...chain]) {
      result = own(key) ?? result;
    }
    return result;
  }

  Future<void> save(String key, CollectionSort? value) async {
    if (value == null) {
      await preferences.remove('$prefix$key');
    } else {
      await preferences.setString('$prefix$key', value.encoded);
    }
  }
}

int compareNaturalNames(String left, String right) {
  final split = RegExp(r'\d+|\D+');
  final a = split.allMatches(left.toLowerCase()).map((m) => m[0]!).toList();
  final b = split.allMatches(right.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < a.length && i < b.length; i++) {
    final x = BigInt.tryParse(a[i]), y = BigInt.tryParse(b[i]);
    final order = x != null && y != null
        ? x.compareTo(y)
        : a[i].compareTo(b[i]);
    if (order != 0) return order;
  }
  return a.length.compareTo(b.length);
}
