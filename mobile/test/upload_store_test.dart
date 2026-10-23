import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:imagefind_mobile/src/saf_documents.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/upload_api.dart';
import 'package:imagefind_mobile/src/upload_store.dart';
import 'upload_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late OfflineDatabase database;
  late UploadStore store;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('imagefind-upload-store');
    useSupportDirectory(sandbox);
    database = OfflineDatabase(NativeDatabase.memory());
    store = UploadStore(database);
  });

  tearDown(() async {
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  test(
    'a durable seekable SAF document is borrowed without creating a full copy',
    () async {
      const channel = MethodChannel('imagefind/test-direct-document');
      final source = await writePayload(sandbox, 'original.mp4', 32);
      var opens = 0, closes = 0, stages = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'openDocument') {
          opens++;
          return {'handle': 'h$opens', 'path': source.path, 'size': 32};
        }
        if (call.method == 'closeDocument') {
          closes++;
          return null;
        }
        if (call.method == 'stageDocument') {
          stages++;
          throw StateError('unexpected copy');
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final direct = UploadStore(
        database,
        documents: PlatformDocumentStager(channel: channel),
      );
      const uri = 'content://documents/video';
      final adopted = await direct.adoptDocument(
        key: 'direct',
        uri: uri,
        filename: 'original.mp4',
      );
      expect(adopted.path, uri);
      final readable = await direct.openReadable(uri);
      expect(
        await File(readable.path).readAsBytes(),
        await source.readAsBytes(),
      );
      await readable.close();
      await direct.release('direct');
      expect(stages, 0);
      expect(opens, closes);
      expect(await source.exists(), isTrue);
      expect(await direct.stagedFile('direct'), isNull);
    },
  );

  test('file browser picker returns all selected document URIs', () async {
    const channel = MethodChannel('imagefind/test-multiple-files');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickVideoFiles');
      return [
        {'uri': 'content://documents/a', 'name': 'a.mp4', 'size': 12},
        {'uri': 'content://documents/b', 'name': 'b.mkv', 'size': 24},
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final files = await PlatformDocumentStager(
      channel: channel,
    ).pickVideos(fromFiles: true);
    expect(files!.map((file) => file.name), ['a.mp4', 'b.mkv']);
    expect(files.map((file) => file.sizeBytes), [12, 24]);
  });

  test('hash rejects a shorter file than the recorded document size', () async {
    final file = await writePayload(sandbox, 'short.mp4', 3);
    await expectLater(
      hashUploadFile(file.path, expectedSize: 12),
      throwsA(isA<FileSystemException>()),
    );
  });

  Future<String> insertRow({
    String key = 'k1',
    String filename = 'movie.mp4',
    int sizeBytes = 12,
    String sourcePath = '',
    String localPath = '',
    String status = 'queued',
    String? uploadId,
  }) async {
    await store.save(
      UploadEntriesCompanion.insert(
        key: key,
        sourceId: 's1',
        filename: filename,
        sizeBytes: sizeBytes,
        sourcePath: Value(sourcePath),
        localPath: Value(localPath),
        status: Value(status),
        uploadId: uploadId == null ? const Value.absent() : Value(uploadId),
      ),
    );
    return key;
  }

  test('full file hash streams on an isolate and reports progress', () async {
    final file = File('${sandbox.path}/large.mp4');
    final bytes = Uint8List(4 * 1024 * 1024 + 17)
      ..fillRange(0, 4 * 1024 * 1024 + 17, 97);
    await file.writeAsBytes(bytes);
    final progress = <double>[];
    expect(
      await hashUploadFile(file.path, onProgress: progress.add),
      chunkDigest(bytes),
    );
    expect(progress.last, 1);
  });

  test('hash cancellation and unreadable files require no retry', () async {
    await expectLater(
      hashUploadFile('missing', isCancelled: () => true),
      throwsA(isA<UploadPaused>()),
    );
    await expectLater(
      hashUploadFile('${sandbox.path}/missing'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('remembered hash survives orphan sweep for file re-selection', () async {
    await insertRow();
    await store.rememberContentHash('k1', 'a' * 64);
    await store.sweepOrphans();
    expect(await store.contentHash('k1'), 'a' * 64);
    await store.release('k1');
    expect(await store.contentHash('k1'), isNull);
  });

  group('retry policy', () {
    test('retries transport failures but never a deliberate pause', () {
      expect(isRetryableUploadError(const ApiException('boom')), isTrue);
      expect(
        isRetryableUploadError(const ApiException('boom', statusCode: 503)),
        isTrue,
      );
      expect(
        isRetryableUploadError(const ApiException('boom', statusCode: 429)),
        isTrue,
      );
      expect(
        isRetryableUploadError(const ApiException('quota', statusCode: 400)),
        isFalse,
      );
      expect(
        isRetryableUploadError(const ApiException('auth', statusCode: 403)),
        isFalse,
      );
      expect(isRetryableUploadError(const UploadPaused()), isFalse);
      expect(isRetryableUploadError(const UploadTaskGone('gone')), isFalse);
      expect(
        isRetryableUploadError(const SocketException('network down')),
        isTrue,
      );
      // A router/gateway HTML error page is transient, not a client error.
      expect(
        isRetryableUploadError(
          const ApiResponseFormatException('非 JSON 响应', statusCode: 200),
        ),
        isTrue,
      );
    });

    test('backoff grows then saturates and stays bounded by jitter', () {
      expect(uploadRetryDelay(0).inMilliseconds, 1000);
      expect(uploadRetryDelay(1).inMilliseconds, 3000);
      expect(uploadRetryDelay(2).inMilliseconds, 7000);
      expect(uploadRetryDelay(9).inMilliseconds, 7000);
      expect(uploadRetryDelay(2, seed: 99).inMilliseconds, lessThan(9100));
      expect(uploadRetryDelay(2, seed: 99).inMilliseconds, greaterThan(7000));
    });

    test('chunk digest matches the server contract', () {
      final bytes = Uint8List.fromList(utf8.encode('abc'));
      expect(
        chunkDigest(bytes),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });
  });

  group('queue persistence', () {
    test('rows survive a restart and keep FIFO order', () async {
      await insertRow(key: 'first', filename: 'a.mp4');
      await insertRow(key: 'second', filename: 'b.mp4');

      final other = OfflineDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      expect(
        await UploadStore(other).queue(),
        isEmpty,
        reason: 'separate database',
      );

      final rows = await store.resumable();
      expect(rows.map((row) => row.key), ['first', 'second']);
      expect(await store.row('first'), isNotNull);
    });

    test('patch updates only the requested columns', () async {
      await insertRow();
      await store.patch(
        'k1',
        uploadId: 'upload-9',
        chunkSize: 4,
        totalChunks: 3,
        received: {2, 0},
        bytesSent: 8,
        status: 'uploading',
      );

      final row = (await store.row('k1'))!;
      expect(row.uploadId, 'upload-9');
      expect(row.chunkSize, 4);
      expect(row.totalChunks, 3);
      expect(jsonDecode(row.receivedJson), [0, 2]);
      expect(row.bytesSent, 8);
      expect(row.status, 'uploading');
      expect(row.filename, 'movie.mp4');

      await store.patch('k1', clearUploadId: true, clearError: true);
      final cleared = (await store.row('k1'))!;
      expect(cleared.uploadId, isNull);
      expect(cleared.error, isNull);
    });

    test('release removes the row and its staged payload', () async {
      final payload = await writePayload(sandbox, 'source.mp4', 12);
      final staged = await store.adoptFile(
        key: 'k1',
        file: FakePlatformFile(payload.path, name: 'movie.mp4'),
      );
      await insertRow(localPath: staged.path, sizeBytes: staged.sizeBytes);

      expect(await File(staged.path).exists(), isTrue);
      await store.release('k1');

      expect(await store.row('k1'), isNull);
      expect(await File(staged.path).exists(), isFalse);
    });
  });

  group('payload staging', () {
    test(
      'direct paths borrow the original without duplicating or deleting it',
      () async {
        final payload = await writePayload(sandbox, 'source.mp4', 4096);
        final original = payload.readAsBytesSync();
        var copied = 0;

        final staged = await store.adoptPath(
          key: 'k1',
          sourcePath: payload.path,
          filename: '我在 NAS 的视频.mp4',
          onProgress: (done, _) => copied = done,
        );

        expect(staged.sizeBytes, 4096);
        expect(File(staged.path).readAsBytesSync(), original);
        expect(staged.path, payload.path);
        // A rename is not a copy, so no progress was reported.
        expect(copied, 0);
        expect(await payload.exists(), isTrue);
        await insertRow(sizeBytes: 4096, localPath: staged.path);
        await store.release('k1');
        expect(await payload.exists(), isTrue);
      },
    );

    test('a pathless pick is streamed and reports progress', () async {
      final bytes = Uint8List.fromList(
        List<int>.generate(4096, (i) => i % 251),
      );
      final progress = <int>[];

      final staged = await store.adoptFile(
        key: 'k1',
        file: FakePlatformFile(null, name: 'gallery.mov', bytes: bytes),
        onProgress: (done, _) => progress.add(done),
      );

      expect(staged.sizeBytes, 4096);
      expect(File(staged.path).readAsBytesSync(), bytes);
      expect(progress, isNotEmpty);
      expect(progress.last, 4096);
    });

    test('a missing source asks for a re-selection', () async {
      expect(
        () => store.adoptPath(
          key: 'k1',
          sourcePath: '${sandbox.path}${Platform.pathSeparator}nope.mp4',
          filename: 'nope.mp4',
        ),
        throwsA(isA<ApiException>()),
      );
    });

    test(
      'sweep drops unknown directories and flags missing payloads',
      () async {
        final orphan = Directory(
          '${(await store.root()).path}${Platform.pathSeparator}orphan',
        );
        await orphan.create(recursive: true);
        await File(
          '${orphan.path}${Platform.pathSeparator}a.mp4',
        ).writeAsBytes(const [1, 2, 3]);
        await insertRow(key: 'k2', localPath: '${sandbox.path}/gone.mp4');

        final removed = await store.sweepOrphans();

        expect(removed, 1);
        expect(await orphan.exists(), isFalse);
        final row = (await store.row('k2'))!;
        expect(row.status, 'failed');
        expect(row.error, uploadReselectMessage);
        expect(row.localPath, isEmpty);
      },
    );

    test('a staged payload with no recorded path is re-adopted', () async {
      final payload = await writePayload(sandbox, 'source.mp4', 32);
      await insertRow(sizeBytes: 32, sourcePath: payload.path);
      // Simulate a process death between the rename and the row update.
      final staged = await store.adoptFile(
        key: 'k1',
        file: FakePlatformFile(payload.path, name: 'movie.mp4'),
      );
      expect((await store.row('k1'))!.localPath, isEmpty);

      expect(await store.recoverStaged(), 1);
      expect((await store.row('k1'))!.localPath, staged.path);
      expect(await store.recoverStaged(), 0, reason: 'idempotent');
    });

    test(
      'interrupted native copies are never recovered as complete files',
      () async {
        await insertRow(sizeBytes: 32);
        final directory = Directory('${(await store.root()).path}/k1');
        await directory.create(recursive: true);
        await File(
          '${directory.path}/movie.mp4.part',
        ).writeAsBytes(List.filled(16, 7));
        expect(await store.stagedFile('k1'), isNull);
        expect(await store.recoverStaged(), 0);
        expect((await store.row('k1'))!.localPath, isEmpty);
      },
    );

    test(
      'an abandoned retry payload is pruned after the retention window',
      () async {
        final payload = await writePayload(sandbox, 'source.mp4', 16);
        final staged = await store.adoptFile(
          key: 'k1',
          file: FakePlatformFile(payload.path, name: 'movie.mp4'),
        );
        await insertRow(
          sizeBytes: 16,
          localPath: staged.path,
          status: 'failed',
        );
        await store.patch('k1', error: '网络中断');

        expect(await store.pruneStalePayloads(), 0, reason: 'too recent');
        expect(await store.pruneStalePayloads(maxAge: Duration.zero), 1);
        final row = (await store.row('k1'))!;
        expect(row.localPath, isEmpty);
        expect(row.error, uploadReselectMessage);
        expect(await File(staged.path).exists(), isFalse);
      },
    );
  });
  test('content hash cache invalidates same-size modified original', () async {
    final file = File('${sandbox.path}/original.mp4');
    await file.writeAsString('first-content');
    final digest = await hashUploadFile(file.path);
    await store.rememberContentHash(
      'cache',
      digest,
      fingerprint: await store.payloadFingerprint(file.path),
    );
    expect(await store.reusableContentHash('cache', file.path), digest);
    await file.writeAsString('other-content');
    await file.setLastModified(DateTime.now().add(const Duration(seconds: 2)));
    expect(await store.reusableContentHash('cache', file.path), isNull);
    expect(await store.contentHash('cache'), digest);
  });

  test(
    'paused hashing continues from retained state without rereading the prefix',
    () async {
      final file = File('${sandbox.path}/large.mp4');
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(128 * 1024 * 1024);
      await handle.close();
      var cancel = false;
      var pausedProgress = 0.0;
      await expectLater(
        hashUploadFile(
          file.path,
          cacheKey: 'pause-test:identity',
          isCancelled: () => cancel,
          onProgress: (progress) {
            pausedProgress = progress;
            if (progress > 0) cancel = true;
          },
        ),
        throwsA(isA<UploadPaused>()),
      );
      double? firstResumed;
      final resumed = await hashUploadFile(
        file.path,
        cacheKey: 'pause-test:identity',
        onProgress: (progress) {
          firstResumed ??= progress;
        },
      );
      expect(firstResumed, greaterThanOrEqualTo(pausedProgress));
      expect(resumed, await hashUploadFile(file.path));
    },
  );

  test(
    'a document truncated during hashing reports early EOF, never a digest',
    () async {
      final file = File('${sandbox.path}/truncated.mp4');
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(128 * 1024 * 1024);
      await handle.close();
      var cancel = false;
      const cacheKey = 'truncate-test:identity';
      addTearDown(() => forgetHashSessions('truncate-test'));
      await expectLater(
        hashUploadFile(
          file.path,
          cacheKey: cacheKey,
          isCancelled: () => cancel,
          onProgress: (progress) {
            if (progress > 0) cancel = true;
          },
        ),
        throwsA(isA<UploadPaused>()),
      );
      await file.writeAsBytes([]);
      await expectLater(
        hashUploadFile(file.path, cacheKey: cacheKey),
        throwsA(
          isA<FileSystemException>().having(
            (error) => error.message,
            'message',
            contains('文件读取提前结束：已读取'),
          ),
        ),
      );
    },
  );
}
