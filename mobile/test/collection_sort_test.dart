import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:imagefind_mobile/src/collection_sort.dart';

void main() {
  test(
    'level overrides inherit, persist and stay isolated per server and account',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = CollectionSortStore(prefs, 'https://one', 'admin');
      await store.save('list', const CollectionSort('name'));
      expect(store.effective(['collection:a', 'group:b']).field, 'name');
      await store.save('group:b', const CollectionSort('added', true));
      await store.save('collection:a', const CollectionSort('updated'));
      expect(
        store.effective(['collection:a', 'group:b', 'group:c']).field,
        'added',
      );
      expect(store.effective(['collection:a', 'group:b']).descending, isTrue);
      await store.save('group:b', null);
      final restored = CollectionSortStore(prefs, 'https://one', 'admin');
      expect(restored.effective(['collection:a', 'group:b']).field, 'updated');
      expect(
        CollectionSortStore(
          prefs,
          'https://two',
          'admin',
        ).effective(['collection:a']).field,
        'default',
      );
      expect(
        CollectionSortStore(
          prefs,
          'https://one',
          'other',
        ).effective(['collection:a']).field,
        'default',
      );
    },
  );
  test('natural names compare long numeric runs without integer overflow', () {
    final names = ['照片10', '照片2', '照片100000000000000000000000000', '照片1'];
    names.sort(compareNaturalNames);
    expect(names, ['照片1', '照片2', '照片10', '照片100000000000000000000000000']);
    expect(CollectionSort.decode('{bad json'), isNull);
  });
}
