import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:imagefind_mobile/src/state.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/offline_catalog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late OfflineDatabase db;
  late OfflineCatalog catalog;
  late ImageFindApi api;
  late Directory root;
  setUp(() async {
    HttpOverrides.global = null;
    db = OfflineDatabase(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('normal-offline-');
    catalog = OfflineCatalog(db, rootOverride: root);
    api = ImageFindApi(const FlutterSecureStorage(), offlineCatalog: catalog)
      ..debugConfigure('http://127.0.0.1:1');
  });
  tearDown(() async {
    await catalog.settled;
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'saved login enters normal navigation before verification finishes',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final pending = Completer<bool>();
      final session = SessionController(_RestoredApi(pending));
      addTearDown(session.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(session.state.stage, SessionStage.authenticated);
      pending.complete(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(session.state.stage, SessionStage.login);
    },
  );
  const video = {
    'id': 'v',
    'title': '已缓存视频',
    'duration_ms': 60000,
    'favorited': 1,
    'progress_ms': 1234,
  };
  test(
    'normal home, library and detail use persistent metadata while offline',
    () async {
      final scope = api.offlineNamespace!;
      await catalog.save(scope, video);
      await catalog.saveView(scope, api.catalogKey('home'), {
        'recent': {
          'items': [video],
        },
      });
      await catalog.saveView(
        scope,
        api.catalogKey('videos/page', {'limit': 24}),
        {
          'items': [video],
          'next_cursor': null,
        },
      );
      api.markNetworkUnavailable();
      expect((await api.home()).recent.single.title, '已缓存视频');
      expect((await api.video('v')).favorited, isTrue);
      expect(
        (await api.getMap('videos/page', query: {'limit': 24}))['items'],
        hasLength(1),
      );
    },
  );
  test(
    'media endpoints restore cached images without a network request',
    () async {
      final scope = api.offlineNamespace!;
      await catalog.save(scope, {
        ...video,
        'id': 'image',
        'media_type': 'image',
        'duration_ms': null,
      });
      api.markNetworkUnavailable();
      expect((await api.video('image')).isImage, isTrue);
      expect((await api.videos()).single.id, 'image');
    },
  );
  test(
    'cache is isolated by query and server and never stores credentials',
    () async {
      final scope = api.offlineNamespace!;
      await catalog.saveView(scope, 'home?', {
        'recent': {
          'items': [
            {
              ...video,
              'token': 'secret',
              'playback_url': 'https://signed?token=x',
              'config': {'password': 'secret'},
            },
          ],
        },
        'csrf': 'secret',
      });
      final cached = await catalog.view(scope, 'home?');
      expect(cached.toString(), isNot(contains('secret')));
      expect(cached.toString(), isNot(contains('https://signed')));
      expect(await catalog.view(scope, 'home?other'), isNull);
      expect(
        await catalog.view(catalog.namespace('http://other'), 'home?'),
        isNull,
      );
      await catalog.clear(scope);
      expect(await catalog.view(scope, 'home?'), isNull);
    },
  );
  test(
    'connection loss automatically falls back inside the normal home API',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      api = ImageFindApi(const FlutterSecureStorage(), offlineCatalog: catalog)
        ..debugConfigure('http://127.0.0.1:${server.port}');
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'recent': {
              'items': [video],
            },
          }),
        );
        await request.response.close();
      });
      expect((await api.home()).recent.single.id, 'v');
      await catalog.settled;
      await server.close(force: true);
      api.catalogMemory.clear();
      expect((await api.home()).recent.single.id, 'v');
      expect(api.networkUnavailable.value, isTrue);
    },
  );
  test(
    'an explicit authentication failure is never hidden by a saved response',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      api = ImageFindApi(const FlutterSecureStorage(), offlineCatalog: catalog)
        ..debugConfigure('http://127.0.0.1:${server.port}');
      await catalog.saveView(api.offlineNamespace!, api.catalogKey('home'), {
        'recent': {
          'items': [video],
        },
      });
      server.listen((request) async {
        request.response.statusCode = 401;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'detail': '登录已失效'}));
        await request.response.close();
      });
      await expectLater(
        api.home(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 401)),
      );
      expect(api.networkUnavailable.value, isFalse);
    },
  );
  test('saved views survive reopening the catalog', () async {
    await catalog.saveView(api.offlineNamespace!, 'collections?', [
      {
        'id': 'c',
        'name': '已访问合集',
        'videos': [video],
      },
    ]);
    final reopened = OfflineCatalog(db, rootOverride: root);
    expect(
      (await reopened.view(api.offlineNamespace!, 'collections?'))[0]['name'],
      '已访问合集',
    );
  });
}

class _RestoredApi extends ImageFindApi {
  _RestoredApi(this.verification) : super(const FlutterSecureStorage()) {
    debugConfigure('http://127.0.0.1:1');
  }
  final Completer<bool> verification;
  @override
  Future<bool> restore() async => true;
  @override
  Future<bool> finishPendingOAuth() async => false;
  @override
  Future<bool> verifySession() => verification.future;
}
