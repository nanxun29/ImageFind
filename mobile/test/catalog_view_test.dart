import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/catalog_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('each collection level and category remembers its own view', () async {
    SharedPreferences.setMockInitialValues({});
    final api = ImageFindApi(const FlutterSecureStorage());
    expect(await readListView(api, 'collection:c1/root'), false);
    await saveListView(api, 'collection:c1/root', true);
    expect(await readListView(api, 'collection:c1/root'), true);
    expect(await readListView(api, 'collection:c1/nested'), false);
    expect(await readListView(api, 'tag:t1'), false);
    await saveListView(api, 'tag:t1', true);
    await saveListView(api, 'collection:c1/root', false);
    expect(await readListView(api, 'tag:t1'), true);
  });
}
