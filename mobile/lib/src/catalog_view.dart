import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';

String catalogViewKey(ImageFindApi api, String page) =>
    'catalog-view-v1:${Uri.encodeComponent(api.serverRoot ?? '')}:${api.transferSession['account']}:$page';
Future<bool> readListView(ImageFindApi api, String page) async =>
    (await SharedPreferences.getInstance()).getBool(
      catalogViewKey(api, page),
    ) ??
    false;
Future<void> saveListView(ImageFindApi api, String page, bool list) async =>
    (await SharedPreferences.getInstance()).setBool(
      catalogViewKey(api, page),
      list,
    );
