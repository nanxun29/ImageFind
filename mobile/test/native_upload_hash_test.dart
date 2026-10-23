import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/native_upload_hash.dart';
import 'package:imagefind_mobile/src/upload_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('imagefind/test-native-hash');
  const hasher = NativeUploadHasher(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('64 bit channel preserves complete counts beyond 4 GiB', () async {
    const size = 4294967297;
    final digest = List.filled(64, 'a').join();
    var disposed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'uploadHashDispose') {
        disposed = true;
        return null;
      }
      expect(call.arguments['size'], size);
      return {'read': size, 'total': size, 'digest': digest};
    });
    expect(await hasher.hash('/file', size: size), digest);
    expect(disposed, isTrue);
  });

  test('negative count is an internal error, not a missing file', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'uploadHashDispose') return null;
      return {'read': -342433281, 'total': 1805050367};
    });
    await expectLater(
      hasher.hash('/file', size: 1805050367),
      throwsA(isA<StateError>()),
    );
  });

  test('pause retains native session; resume uses the same key', () async {
    var starts = 0;
    final commands = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      commands.add(call.method);
      expect(call.arguments['key'], 'task:identity');
      if (call.method == 'uploadHashStart') {
        starts++;
        return {
          'read': starts == 1 ? 5 : 10,
          'total': 10,
          if (starts > 1) 'digest': List.filled(64, 'b').join(),
        };
      }
      return null;
    });
    await expectLater(
      hasher.hash(
        '/fd',
        size: 10,
        cacheKey: 'task:identity',
        isCancelled: () => true,
      ),
      throwsA(isA<UploadPaused>()),
    );
    expect(commands, ['uploadHashStart', 'uploadHashPause']);
    await hasher.hash('/new-fd', size: 10, cacheKey: 'task:identity');
    expect(commands.last, 'uploadHashDispose');
  });

  test('native EOF remains a recoverable read error', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'uploadHashDispose') return null;
      return {'read': 3, 'total': 10, 'error': '提前结束', 'errorKind': 'read'};
    });
    await expectLater(
      hasher.hash('/file', size: 10),
      throwsA(isA<FileSystemException>()),
    );
  });
}
