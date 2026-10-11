import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';

/// Accepts connections; when [response] is given it is written back as soon as
/// the request arrives, otherwise the peer is never answered.
Future<ServerSocket> rawServer(List<int>? response) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) {
    var answered = false;
    socket.listen(
      (_) {
        if (response == null || answered) return;
        answered = true;
        socket.add(response);
        socket.flush().whenComplete(socket.destroy);
      },
      onError: (_) {},
      cancelOnError: true,
    );
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // The widget test binding installs a fake HttpClient that answers 400 to
    // every request; these tests need real sockets.
    HttpOverrides.global = null;
  });

  test('a request that never answers fails as a bounded timeout', () async {
    // What a request stalled in a lossy link's retransmit queue looks like: the
    // peer accepts the connection and nothing ever comes back.
    final server = await rawServer(null);
    addTearDown(() => server.close());

    final api = ImageFindApi(
      const FlutterSecureStorage(),
      requestTimeout: const Duration(milliseconds: 400),
    );
    api.debugConfigure('http://127.0.0.1:${server.port}');

    final stopwatch = Stopwatch()..start();
    await expectLater(
      api.getMap('uploads/whatever'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('响应超时'),
        ),
      ),
    );
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a gateway HTML page is reported instead of a parse crash', () async {
    final body = utf8.encode('<!doctype html><html>router error</html>');
    final header = ascii.encode(
      'HTTP/1.1 200 OK\r\n'
      'Content-Type: text/html\r\n'
      'Content-Length: ${body.length}\r\n'
      'Connection: close\r\n\r\n',
    );
    final server = await rawServer([...header, ...body]);
    addTearDown(() => server.close());

    final api = ImageFindApi(const FlutterSecureStorage());
    api.debugConfigure('http://127.0.0.1:${server.port}');

    await expectLater(
      api.getMap('uploads/whatever'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('非 JSON 响应'),
        ),
      ),
    );
  });
}
