import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local logout completes while server revocation never responds',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        /* Deliberately stalled remote logout. */
      });
      addTearDown(() => server.close(force: true));
      final api = ImageFindApi(const FlutterSecureStorage());
      api.useTransferSession({
        'server': 'http://127.0.0.1:${server.port}/',
        'cookie': 'session=local-test',
        'refresh_token': 'test-refresh',
      });
      final timer = Stopwatch()..start();
      await api.logout().timeout(const Duration(seconds: 1));
      expect(api.transferSession['cookie'], isNull);
      expect(api.transferSession['refresh_token'], isNull);
      expect(timer.elapsedMilliseconds, lessThan(1000));
    },
  );
}
