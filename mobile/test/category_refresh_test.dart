import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'accepting a classification suggestion refreshes cached video tags',
    () async {
      HttpOverrides.global = null;
      var accepted = false;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path.endsWith('/tag-suggestions/decide')) {
          await request.drain<void>();
          accepted = true;
          request.response.write('{"ok":true}');
        } else {
          request.response.write(
            jsonEncode([
              {
                'id': 'v',
                'tag_items': accepted
                    ? [
                        {'id': 'travel', 'name': '旅行'},
                      ]
                    : [],
              },
            ]),
          );
        }
        await request.response.close();
      });
      try {
        final api = ImageFindApi(const FlutterSecureStorage())
          ..debugConfigure('http://127.0.0.1:${server.port}');
        expect((await api.catalogList('videos')).single['tag_items'], isEmpty);
        final refreshed = Completer<void>();
        final subscription = api.catalogMemory.changes.listen((key) {
          final rows = api.catalogMemory.peek<List<Map<String, dynamic>>>(
            api.catalogKey('videos'),
          );
          if (rows != null &&
              (rows.single['tag_items'] as List).isNotEmpty &&
              !refreshed.isCompleted)
            refreshed.complete();
        });
        try {
          await api.postMap(
            'tag-suggestions/decide',
            data: {
              'suggestion_ids': ['suggestion'],
              'action': 'accept',
            },
          );
          await api.catalogList('videos');
          await refreshed.future.timeout(const Duration(seconds: 5));
          expect((await api.catalogList('videos')).single['tag_items'], [
            {'id': 'travel', 'name': '旅行'},
          ]);
        } finally {
          await subscription.cancel();
        }
      } finally {
        await server.close(force: true);
      }
    },
  );
}
