import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late String address;
  var responseCode = 200;
  var deviceSupport = false;
  var refreshCode = 200;
  var refreshCalls = 0;
  final refreshIds = <String>[];
  Completer<void>? loginGate;
  Completer<void>? loginStarted;
  final seenCookies = <String?>[];

  setUp(() async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    responseCode = 200;
    deviceSupport = false;
    refreshCode = 200;
    refreshCalls = 0;
    refreshIds.clear();
    loginGate = null;
    loginStarted = null;
    seenCookies.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      seenCookies.add(request.headers.value(HttpHeaders.cookieHeader));
      request.response.headers.contentType = ContentType.json;
      final path = request.uri.path;
      if (path.endsWith('/status')) {
        request.response.write(
          jsonEncode({
            'configured': true,
            'version': '0.5.51',
            'access_mode': 'direct',
          }),
        );
      } else if (path.endsWith('/auth/device/refresh')) {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        refreshCalls++;
        refreshIds.add('${body['request_id']}');
        request.response.statusCode = refreshCode;
        if (refreshCode == 200) {
          responseCode = 200;
          request.response.write(
            jsonEncode({
              'session_token': 'renewed-session',
              'csrf_token': 'renewed-csrf',
              'refresh_token': 'next-refresh-token',
              'device_id': 'test-device',
            }),
          );
        } else {
          request.response.write(
            jsonEncode({'detail': 'temporarily unavailable'}),
          );
        }
      } else if (path.endsWith('/auth/device/login') && !deviceSupport) {
        await request.drain<void>();
        request.response.statusCode = 404;
        request.response.write(jsonEncode({'detail': 'not found'}));
      } else if (path.endsWith('/auth/login') ||
          path.endsWith('/auth/device/login')) {
        await request.drain<void>();
        loginStarted?.complete();
        if (loginGate != null) await loginGate!.future;
        request.response.headers.add(
          'set-cookie',
          'imagefind_session=stored-session; HttpOnly; Path=/',
        );
        request.response.write(
          jsonEncode({
            'authenticated': true,
            'csrf_token': 'stored-csrf',
            if (deviceSupport) 'refresh_token': 'first-refresh-token',
            if (deviceSupport) 'device_id': 'test-device',
          }),
        );
      } else if (path.endsWith('/auth/me')) {
        request.response.statusCode = responseCode;
        request.response.write(
          jsonEncode(
            responseCode == 200
                ? {'authenticated': true, 'csrf': 'renewed-csrf'}
                : {'detail': 'temporarily unavailable'},
          ),
        );
      } else {
        request.response.write('{}');
      }
      await request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  ImageFindApi client() => ImageFindApi(const FlutterSecureStorage());

  test('cold restart restores address, cookie and CSRF', () async {
    final first = client();
    await first.connect(address);
    await first.login('synthetic-password');
    final restored = client();
    expect(await restored.restore(), isTrue);
    expect(restored.serverRoot, '$address/');
    expect(await restored.verifySession(), isTrue);
    expect(seenCookies.last, 'imagefind_session=stored-session');
    expect(restored.transferSession['csrf'], 'renewed-csrf');
  });

  test(
    'logout and non-remembered login keep address without durable credentials',
    () async {
      final first = client();
      await first.connect(address);
      await first.login('synthetic-password', remember: false);
      expect(await first.verifySession(), isTrue);
      final restarted = client();
      expect(await restarted.restore(), isFalse);
      expect(restarted.serverRoot, '$address/');
      await first.login('synthetic-password');
      await first.logout();
      final loggedOut = client();
      expect(await loggedOut.restore(), isFalse);
      expect(loggedOut.serverRoot, '$address/');
    },
  );

  test(
    'transient failure preserves credentials; explicit 401 is distinguishable',
    () async {
      final first = client();
      await first.connect(address);
      await first.login('synthetic-password');
      responseCode = 503;
      await expectLater(first.verifySession(), throwsA(isA<ApiException>()));
      final restored = client();
      expect(await restored.restore(), isTrue);
      responseCode = 401;
      expect(await restored.verifySession(), isFalse);
      responseCode = 200;
      expect(await restored.verifySession(), isTrue);
    },
  );

  test(
    'an old login response cannot restore credentials after logout',
    () async {
      final api = client();
      await api.connect(address);
      loginGate = Completer<void>();
      loginStarted = Completer<void>();
      final pending = api.login('synthetic-password');
      final rejected = expectLater(pending, throwsA(isA<ApiException>()));
      await loginStarted!.future;
      await api.logout();
      loginGate!.complete();
      await rejected;
      expect(await client().restore(), isFalse);
      expect(api.transferSession['cookie'], isNull);
    },
  );

  test('legacy secure storage migrates to server-bound session', () async {
    FlutterSecureStorage.setMockInitialValues({
      'imagefind.server': address,
      'imagefind.session.cookie': 'imagefind_session=legacy-session',
      'imagefind.session.csrf': 'legacy-csrf',
    });
    final restored = client();
    expect(await restored.restore(), isTrue);
    expect(restored.transferSession['csrf'], 'legacy-csrf');
    expect(await client().restore(), isTrue);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('imagefind.server', 'http://127.0.0.1:1/');
    expect(
      await client().restore(),
      isFalse,
      reason: 'never attach another server\'s cookie',
    );
  });

  test(
    'probing another server never sends old credentials or loses session on failure',
    () async {
      final first = client();
      await first.connect(address);
      await first.login('synthetic-password');
      await first.connect(address);
      expect(seenCookies.last, isNull);
      await expectLater(
        first.connect('http://127.0.0.1:1'),
        throwsA(isA<ApiException>()),
      );
      expect(first.serverRoot, '$address/');
      expect(await first.verifySession(), isTrue);
    },
  );

  test(
    'controller restores valid session directly into authenticated state',
    () async {
      final first = client();
      await first.connect(address);
      await first.login('synthetic-password');
      final controller = SessionController(client());
      addTearDown(controller.dispose);
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (controller.state.stage == SessionStage.booting &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(controller.state.stage, SessionStage.authenticated);
    },
  );
  test(
    'expired device session renews once for concurrent verification',
    () async {
      deviceSupport = true;
      final api = client();
      await api.connect(address);
      await api.login('synthetic-password');
      responseCode = 401;
      expect(await Future.wait([api.verifySession(), api.verifySession()]), [
        true,
        true,
      ]);
      expect(refreshCalls, 1);
      final restored = client();
      expect(await restored.restore(), isTrue);
      expect(restored.transferSession['refresh_token'], 'next-refresh-token');
      expect(
        restored.mediaHeaders[HttpHeaders.cookieHeader],
        'imagefind_session=renewed-session',
      );
    },
  );

  test(
    'transient renewal preserves session and retries the same request id',
    () async {
      deviceSupport = true;
      final api = client();
      await api.connect(address);
      await api.login('synthetic-password');
      responseCode = 401;
      refreshCode = 503;
      await expectLater(api.verifySession(), throwsA(isA<ApiException>()));
      final restored = client();
      expect(await restored.restore(), isTrue);
      expect(restored.transferSession['refresh_token'], 'first-refresh-token');
      refreshCode = 200;
      expect(await restored.verifySession(), isTrue);
      expect(refreshCalls, 2);
      expect(refreshIds[0], refreshIds[1]);
    },
  );

  test(
    'saved passwords are isolated per server and survive explicit logout',
    () async {
      final api = client();
      await api.connect(address);
      await api.rememberPassword('saved-password');
      await api.login('synthetic-password');
      await api.logout();
      expect(await api.savedPassword(), 'saved-password');
      await api.connect('$address/another');
      expect(await api.savedPassword(), isNull);
      await api.connect(address);
      await api.rememberPassword(null);
      expect(await api.savedPassword(), isNull);
    },
  );
}
