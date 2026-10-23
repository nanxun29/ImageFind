import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/playback_quality.dart';

class QualityApi extends ImageFindApi {
  QualityApi() : super(const FlutterSecureStorage());
  final released = <String>[];
  final requests = <Object?>[];
  Completer<Map<String, dynamic>>? creation;
  String status = 'ready';
  Map<String, dynamic> result(String id) => {
    'session_id': id,
    'quality': '720p',
    'status': status,
    'source_start_ms': 15000,
    'source_end_ms': 40000,
    'duration_ms': 60000,
    'playlist_url': '/api/v1/previews/key/index.m3u8',
  };
  @override
  Future<Map<String, dynamic>> postMap(String path, {Object? data}) async {
    requests.add(data);
    return creation?.future ?? result('s${requests.length}');
  }

  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async => result(path.split('/').last);
  @override
  Future<void> delete(String path) async {
    released.add(path.split('/').last);
  }
}

void main() {
  test('compatibility lease closes after a late response', () async {
    final api = QualityApi()..creation = Completer<Map<String, dynamic>>();
    final client = PlaybackQualityClient(api);
    final pending = client.prepare(
      'v',
      'compatible',
      20000,
      client.cancelPending(),
    );
    final assertion = expectLater(
      pending,
      throwsA(isA<PlaybackQualityCancelled>()),
    );
    await client.close();
    api.creation!.complete(api.result('preview-late'));
    await assertion;
    expect(api.requests.single, {'start_ms': 20000, 'wait_ready': false});
    expect(api.released, ['preview-late']);
  });
  test('prepared leases retain source timeline and original request', () async {
    final api = QualityApi(), client = PlaybackQualityClient(QualityApi());
    await client.close();
    final playback = PlaybackQualityClient(api);
    final ticket = playback.cancelPending();
    final session = await playback.prepare('v', '720p', 20000, ticket);
    expect(session.startMs, 15000);
    expect(session.endMs, 40000);
    expect(api.requests.single, {'quality': '720p', 'start_ms': 20000});
    playback.active = session;
    playback.cancelPending();
    expect(api.released, isEmpty);
    await playback.close();
    expect(api.released, ['s1']);
  });
  test('late creation after cancellation releases server lease', () async {
    final api = QualityApi()..creation = Completer<Map<String, dynamic>>();
    final client = PlaybackQualityClient(api);
    final pending = client.prepare('v', '720p', 20000, client.cancelPending());
    final assertion = expectLater(
      pending,
      throwsA(isA<PlaybackQualityCancelled>()),
    );
    client.cancelPending();
    api.creation!.complete(api.result('late'));
    await assertion;
    expect(api.released, ['late']);
    await client.close();
  });
  test('late creation after disposal is released', () async {
    final api = QualityApi()..creation = Completer<Map<String, dynamic>>();
    final client = PlaybackQualityClient(api);
    final pending = client.prepare('v', '480p', 20000, client.cancelPending());
    final assertion = expectLater(
      pending,
      throwsA(isA<PlaybackQualityCancelled>()),
    );
    await client.close();
    api.creation!.complete(api.result('late'));
    await assertion;
    expect(api.released, ['late']);
  });
  test('failed preparation is released and can be retried', () async {
    final api = QualityApi()..status = 'failed';
    final client = PlaybackQualityClient(api);
    await expectLater(
      client.prepare('v', '720p', 20000, client.cancelPending()),
      throwsA(isA<ApiException>()),
    );
    expect(api.released, ['s1']);
    api.status = 'ready';
    final session = await client.prepare(
      'v',
      '720p',
      20000,
      client.cancelPending(),
    );
    expect(session.status, 'ready');
    await client.close();
  });
}
