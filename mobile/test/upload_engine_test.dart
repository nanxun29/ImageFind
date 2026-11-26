import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/saf_documents.dart';
import 'package:imagefind_mobile/src/upload_engine.dart';
import 'package:imagefind_mobile/src/upload_store.dart';

import 'upload_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a remembered suspend flag is only stale while the app is resumed', () {
    expect(DeviceUploadController.shouldClearSuspend(null), isTrue);
    expect(
      DeviceUploadController.shouldClearSuspend(AppLifecycleState.resumed),
      isTrue,
    );
    for (final state in [
      AppLifecycleState.paused,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    ]) {
      expect(
        DeviceUploadController.shouldClearSuspend(state),
        isFalse,
        reason: '$state is a real background state',
      );
    }
  });

  late Directory sandbox;
  late OfflineDatabase database;
  late UploadStore store;
  late FakeUploadApi api;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('imagefind-upload-engine');
    useSupportDirectory(sandbox);
    database = OfflineDatabase(NativeDatabase.memory());
    store = UploadStore(database);
    api = FakeUploadApi(chunkSize: 4);
  });

  tearDown(() async {
    await database.close();
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  DeviceUploadController buildEngine({
    int concurrency = 4,
    DocumentStager? documents,
  }) => DeviceUploadController(
    api,
    database,
    observeLifecycle: false,
    wakeLock: (_) async {},
    concurrency: concurrency,
    documents: documents,
  );

  Future<File> seedRow({
    String key = 'k1',
    int sizeBytes = 12,
    String filename = 'movie.mp4',
    String? uploadId,
    bool withPayload = true,
  }) async {
    final payload = await writePayload(sandbox, 'picked-$key.mp4', sizeBytes);
    await store.save(
      UploadEntriesCompanion.insert(
        key: key,
        sourceId: 's1',
        filename: filename,
        sizeBytes: sizeBytes,
        sourcePath: Value(payload.path),
        uploadId: uploadId == null ? const Value.absent() : Value(uploadId),
      ),
    );
    return payload;
  }

  test('offline queues wait and reconnect without failing the file', () async {
    await seedRow();
    final engine = buildEngine();
    addTearDown(engine.dispose);
    await engine.setConnectivity(false);
    engine.onAuthenticated();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.createCount, 0);
    await engine.setConnectivity(true);
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'network reconnected',
    );
    expect(api.createCount, 1);
    expect(api.completeCount, 1);
  });

  for (final truncatedCopy in [false, true]) {
    test(
      'SAF short read falls back once; truncated copy=$truncatedCopy',
      () async {
        const channel = MethodChannel('imagefind/test-document-recovery');
        const uri =
            'content://com.android.providers.media.documents/document/video%3A61239';
        final incomplete = await writePayload(sandbox, 'short.mp4', 3);
        final original = await writePayload(sandbox, 'original.mp4', 12);
        var stages = 0;
        var opens = 0;
        var closes = 0;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'openDocument') {
            opens++;
            return {
              'handle': '$opens',
              'path': incomplete.path,
              'size': 12,
              'identity': 'same-document',
            };
          }
          if (call.method == 'closeDocument') {
            closes++;
            return null;
          }
          if (call.method == 'stageDocument') {
            stages++;
            final dir = Directory('${sandbox.path}/upload_queue/k1');
            await dir.create(recursive: true);
            return (await (truncatedCopy ? incomplete : original).copy(
              '${dir.path}/movie.mp4',
            )).path;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await seedRow();
        await store.patch('k1', sourcePath: uri, localPath: uri);
        final engine = buildEngine(
          documents: PlatformDocumentStager(channel: channel),
        );
        addTearDown(engine.dispose);
        engine.onAuthenticated();
        await waitFor(
          () => engine.state.any(
            (task) => truncatedCopy ? task.status == 'failed' : task.received,
          ),
          description: 'document recovery outcome',
        );
        expect(stages, 1);
        expect(opens, closes);
        expect(api.createCount, truncatedCopy ? 0 : 1);
        if (!truncatedCopy) {
          expect(api.createdHashes.single, await hashUploadFile(original.path));
          expect(api.completeCount, 1);
        }
        expect(await original.exists(), isTrue);
      },
    );
  }

  test(
    'full content hash and client identity enable instant skip without chunks',
    () async {
      final file = await seedRow();
      final expectedHash = await hashUploadFile(file.path);
      api.instantDuplicate = true;
      final engine = buildEngine();
      addTearDown(engine.dispose);
      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any((task) => task.received),
        description: 'instant skip',
      );
      expect(api.createdHashes.single, expectedHash);
      expect(api.createdClientIds.single, isNotEmpty);
      expect(api.chunkLog, isEmpty);
      expect(api.completeCount, 0);
      expect(engine.state.single.deduplicated, isTrue);
      expect(engine.state.single.videoId, 'existing-video');
    },
  );

  test(
    'reselecting identical content after controller restart sends no new chunks',
    () async {
      await seedRow(key: 'first');
      final firstEngine = buildEngine();
      firstEngine.onAuthenticated();
      await waitFor(
        () => firstEngine.state.any((task) => task.received),
        description: 'first upload',
      );
      final initialChunks = api.chunkLog.length;
      expect(initialChunks, greaterThan(0));
      firstEngine.dispose();
      api.instantDuplicate = true;
      await seedRow(key: 'second', filename: 'renamed.mp4');
      final secondEngine = buildEngine();
      addTearDown(secondEngine.dispose);
      secondEngine.onAuthenticated();
      await waitFor(
        () => secondEngine.state.any(
          (task) => task.key == 'second' && task.received,
        ),
        description: 'duplicate after restart',
      );
      expect(api.createdHashes.first, api.createdHashes.last);
      expect(api.chunkLog.length, initialChunks);
      expect(api.completeCount, 1);
      expect(
        secondEngine.state
            .firstWhere((task) => task.key == 'second')
            .deduplicated,
        isTrue,
      );
    },
  );

  test('reselect rejects same-name same-size different content', () async {
    await seedRow();
    await store.rememberContentHash(
      'k1',
      await hashUploadFile(
        (await store.adoptPath(
          key: 'k1',
          sourcePath: '${sandbox.path}/picked-k1.mp4',
          filename: 'movie.mp4',
        )).path,
      ),
    );
    await store.patch('k1', status: 'failed');
    final engine = buildEngine();
    addTearDown(engine.dispose);
    final wrong = File('${sandbox.path}/wrong.mp4');
    await wrong.writeAsBytes(List.filled(12, 255));
    await expectLater(
      engine.reselect('k1', FakePlatformFile(wrong.path, name: 'movie.mp4')),
      throwsA(isA<ApiException>()),
    );
    expect((await store.row('k1'))!.status, 'failed');
  });

  test('sends every chunk, completes, and releases the payload', () async {
    await seedRow();
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'hand-off',
    );

    expect(api.chunkLog, ['upload-1:0', 'upload-1:1', 'upload-1:2']);
    expect(api.completeCount, 1);
    expect(api.tasks['upload-1']!['status'], 'queued');
    // The staged copy is gone and the row is owned by the server from now on.
    expect(await store.row('k1'), isNull);
    expect(engine.state.single.status, 'received');
    expect(engine.state.single.progress, 1);
  });

  test('resume never re-sends chunks the server already has', () async {
    await seedRow(uploadId: 'upload-9');
    api.tasks['upload-9'] = {
      'id': 'upload-9',
      'status': 'receiving',
      'chunk_size': 4,
      'total_chunks': 3,
      'size_bytes': 12,
      'received_chunks': <int>[0, 1],
      'bytes_received': 8,
      'progress': 0.66,
      'filename': 'movie.mp4',
      'source_id': 's1',
    };
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'hand-off',
    );

    expect(api.chunkLog, ['upload-9:2']);
    expect(api.createCount, 0, reason: 'the existing task is reused');
  });

  test('an expired server task is recreated with the same payload', () async {
    await seedRow(uploadId: 'upload-gone');
    api.goneIds.add('upload-gone');
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'hand-off',
    );

    expect(api.createCount, 1);
    expect(api.chunkLog.length, 3);
    expect(api.chunkLog.first, startsWith('upload-1:'));
  });

  test(
    'a transient chunk failure is retried instead of failing the task',
    () async {
      await seedRow();
      api.chunkFailuresRemaining = 2;
      final engine = buildEngine();
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any((task) => task.received),
        description: 'hand-off after retries',
        timeout: const Duration(seconds: 20),
      );

      expect(api.chunkLog.length, 3);
      expect(engine.state.single.status, 'received');
    },
  );

  test(
    'a fatal server rejection fails the task and keeps the payload',
    () async {
      await seedRow();
      api.chunkFailuresRemaining = 9;
      api.chunkFailureStatus = 400;
      final engine = buildEngine();
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any((task) => task.failed),
        description: 'failure',
      );

      expect(
        api.chunkLog,
        isEmpty,
        reason: 'a 400 must not be retried or recorded as progress',
      );
      final row = (await store.row('k1'))!;
      expect(row.status, 'failed');
      expect(row.localPath, isNotEmpty, reason: 'payload stays for a retry');
      expect(engine.state.single.canResume, isTrue);
    },
  );

  test('complete reports missing chunks and they are re-sent', () async {
    await seedRow();
    api.missingOnFirstComplete = 1;
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'hand-off after a completion repair',
      timeout: const Duration(seconds: 20),
    );

    expect(api.completeCount, 2);
    expect(api.chunkLog.where((entry) => entry.endsWith(':0')).length, 2);
  });

  test('pause cancels the in-flight chunk and resume continues it', () async {
    await seedRow(sizeBytes: 100);
    api.blockChunks = Completer<void>();
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.status == 'uploading'),
      description: 'upload start',
    );
    await engine.pause('k1');
    await waitFor(
      () => engine.state.any((task) => task.paused),
      description: 'paused row',
    );

    final paused = (await store.row('k1'))!;
    expect(paused.status, 'paused');
    expect(paused.localPath, isNotEmpty);
    expect(api.chunkLog, isEmpty);

    api.blockChunks = null;
    await engine.resume('k1');
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'resume completes',
    );
    expect(api.chunkLog.length, 25);
  });

  test(
    'cancel discards the server task and preserves the borrowed original',
    () async {
      await seedRow();
      api.blockChunks = Completer<void>();
      final engine = buildEngine();
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any(
          (task) => task.status == 'uploading' && task.uploadId != null,
        ),
        description: 'upload start',
      );
      final staged = (await store.row('k1'))!.localPath;
      await engine.cancel('k1');

      expect(api.cancelCount, 1);
      expect(await store.row('k1'), isNull);
      expect(await File(staged).exists(), isTrue);
      expect(engine.state.where((task) => task.key == 'k1'), isEmpty);
    },
  );

  test(
    'enqueue records rows before any copying and streams pathless picks',
    () async {
      final first = await writePayload(sandbox, 'one.mp4', 8);
      final engine = buildEngine();
      addTearDown(engine.dispose);

      await engine.enqueue([
        FakePlatformFile(first.path, name: 'one.mp4'),
        FakePlatformFile(
          null,
          name: 'two.mp4',
          bytes: await File(first.path).readAsBytes(),
        ),
      ], sourceId: 's1');

      expect(engine.state.length, 2);
      expect(engine.state.map((task) => task.filename), ['one.mp4', 'two.mp4']);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.where((task) => task.received).length == 2,
        description: 'both uploads handed off',
      );
      expect(api.createCount, 2);
      expect(api.createdSizes, [8, 8]);
    },
  );

  test('a restart reconnects a partially uploaded task', () async {
    // First process: rows exist, the payload is staged, some chunks are in.
    final payload = await writePayload(sandbox, 'picked.mp4', 12);
    final staged = await store.adoptPath(
      key: 'k1',
      sourcePath: payload.path,
      filename: 'picked.mp4',
    );
    await store.save(
      UploadEntriesCompanion.insert(
        key: 'k1',
        sourceId: 's1',
        filename: 'picked.mp4',
        sizeBytes: 12,
        localPath: Value(staged.path),
        uploadId: const Value('upload-7'),
        status: const Value('uploading'),
      ),
    );
    api.tasks['upload-7'] = {
      'id': 'upload-7',
      'status': 'receiving',
      'chunk_size': 4,
      'total_chunks': 3,
      'size_bytes': 12,
      'received_chunks': <int>[0],
      'bytes_received': 4,
      'progress': 0.33,
      'filename': 'picked.mp4',
      'source_id': 's1',
    };

    final engine = buildEngine();
    addTearDown(engine.dispose);
    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'restart resume',
    );

    expect(api.chunkLog, ['upload-7:1', 'upload-7:2']);
    expect(api.createCount, 0);
  });

  test(
    'a gateway error page during task lookup is retried, not fatal',
    () async {
      await seedRow(uploadId: 'upload-5');
      api.tasks['upload-5'] = {
        'id': 'upload-5',
        'status': 'receiving',
        'chunk_size': 4,
        'total_chunks': 3,
        'size_bytes': 12,
        'received_chunks': <int>[0, 1],
        'bytes_received': 8,
        'progress': 0.66,
        'filename': 'movie.mp4',
        'source_id': 's1',
      };
      // The first lookup answers with an HTML page, as a router/gateway does.
      api.nonJsonLookupsRemaining = 1;
      final engine = buildEngine();
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any((task) => task.received),
        description: 'hand-off despite the gateway page',
      );

      expect(api.chunkLog, ['upload-5:2']);
      expect(
        api.createCount,
        0,
        reason: 'the existing task must survive a transient gateway error',
      );
    },
  );

  test('a hung task lookup becomes a retryable timeout', () async {
    await seedRow(uploadId: 'upload-6');
    api.tasks['upload-6'] = {
      'id': 'upload-6',
      'status': 'receiving',
      'chunk_size': 4,
      'total_chunks': 3,
      'size_bytes': 12,
      'received_chunks': <int>[0, 1, 2],
      'bytes_received': 12,
      'progress': 1.0,
      'filename': 'movie.mp4',
      'source_id': 's1',
    };
    // A request stalled in the retransmit queue produced no response and no
    // error before; now it fails fast and is retried.
    api.hungLookupsRemaining = 2;
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'hand-off after hung lookups',
      timeout: const Duration(seconds: 30),
    );

    expect(api.chunkLog, isEmpty, reason: 'every chunk was already present');
    expect(api.createCount, 0);
  });

  test(
    'cancel preserves the original even when the server is unreachable',
    () async {
      await seedRow(uploadId: 'upload-8');
      api.tasks['upload-8'] = {
        'id': 'upload-8',
        'status': 'receiving',
        'chunk_size': 4,
        'total_chunks': 3,
        'size_bytes': 12,
        'received_chunks': <int>[],
        'bytes_received': 0,
        'progress': 0.0,
        'filename': 'movie.mp4',
        'source_id': 's1',
      };
      api.blockChunks = Completer<void>();
      api.cancelError = const ApiException('服务器不可用', statusCode: 503);
      final engine = buildEngine();
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => engine.state.any((task) => task.status == 'uploading'),
        description: 'upload start',
      );
      final staged = (await store.row('k1'))!.localPath;

      await expectLater(engine.cancel('k1'), throwsA(isA<ApiException>()));

      expect(await store.row('k1'), isNull);
      expect(await File(staged).exists(), isTrue);
    },
  );

  test(
    'a batch uploads several files in parallel and aggregates progress',
    () async {
      await seedRow(key: 'a', sizeBytes: 8);
      await seedRow(key: 'b', sizeBytes: 8);
      api.blockChunks = Completer<void>();
      final engine = buildEngine(concurrency: 2);
      addTearDown(engine.dispose);

      engine.onAuthenticated();
      await waitFor(
        () => api.tasks.length == 2,
        description: 'two server tasks in flight',
      );

      // Concurrency 2 means both files are being staged/sent at the same time.
      expect(
        engine.state.where((task) => task.status == 'uploading').length,
        2,
      );
      expect(engine.state.length, 2);

      // Release the parked chunks so both workers unwind and close their handles.
      api.blockChunks!.complete();
      await waitFor(
        () => engine.state.where((task) => task.received).length == 2,
        description: 'both handed off',
      );
    },
  );

  test('concurrency 1 keeps later files queued behind the first', () async {
    await seedRow(key: 'a', sizeBytes: 8);
    await seedRow(key: 'b', sizeBytes: 8);
    api.blockChunks = Completer<void>();
    final engine = buildEngine(concurrency: 1);
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => api.tasks.length == 1,
      description: 'one task at a time',
    );
    await waitFor(
      () => engine.state.any((task) => task.status == 'uploading'),
      description: 'first file sending',
    );
    expect(api.tasks.length, 1);
    expect(engine.state.where((task) => task.status == 'queued').length, 1);

    api.blockChunks!.complete();
    await waitFor(
      () => engine.state.where((task) => task.received).length == 2,
      description: 'both handed off',
    );
  });

  test(
    'a batch reports aggregate progress and can be paused, retried, cancelled',
    () async {
      final first = await writePayload(sandbox, 'one.mp4', 8);
      final second = await writePayload(sandbox, 'two.mp4', 16);
      api.blockChunks = Completer<void>();
      final engine = buildEngine(concurrency: 1);
      addTearDown(engine.dispose);

      await engine.enqueueCandidates([
        UploadCandidate.fromFile(
          FakePlatformFile(first.path, name: 'one.mp4'),
          relativePath: '旅行',
        ),
        UploadCandidate(
          filename: 'two.mp4',
          sourcePath: second.path,
          declaredSize: 16,
          relativePath: '旅行/第一天',
        ),
      ], sourceId: 's1');

      // The aggregate is complete before any bytes move: sizes come from the
      // selection, not from staging.
      expect(engine.batch!.total, 2);
      expect(engine.batch!.bytesTotal, 24);
      expect(engine.batch!.pending, 2);
      expect(engine.batch!.settled, 0);
      expect(engine.batch!.progress, 0);

      engine.onAuthenticated();
      await waitFor(
        () => api.tasks.length == 1,
        description: 'first file in flight',
      );

      await engine.pauseBatch();
      // The running worker parks on its cancelled token, so give it a beat to
      // write its own paused status.
      await waitFor(
        () => engine.state.every((task) => !task.inFlight),
        description: 'workers unwound after pausing',
      );
      expect(engine.batch!.pending, 2);
      expect(engine.batch!.failed, 0);
      expect((await store.queue()).map((row) => row.status).toSet(), {
        'paused',
      });

      // Nothing failed yet, so retrying failures is a no-op.
      await engine.resumeFailedBatch();
      await engine.pauseBatch();

      await engine.cancelBatch();
      final batch = engine.batch!;
      expect(batch.cancelled, 2);
      expect(batch.pending, 0);
      expect(batch.finished, isTrue);
      expect(await store.queue(), isEmpty);

      // Release the parked chunk so any worker unwinds and closes its handle.
      if (!api.blockChunks!.isCompleted) api.blockChunks!.complete();
    },
  );

  test(
    'enqueue keeps each candidate sub-directory for folder uploads',
    () async {
      final payload = await writePayload(sandbox, 'clip.mp4', 8);
      final engine = buildEngine(concurrency: 1);
      addTearDown(engine.dispose);

      await engine.enqueueCandidates([
        UploadCandidate.fromFile(
          FakePlatformFile(payload.path, name: 'clip.mp4'),
          relativePath: '旅行/第一天',
        ),
      ], sourceId: 's1');

      final row = (await store.queue()).single;
      expect(row.relativePath, '旅行/第一天');
      expect(row.filename, 'clip.mp4');
    },
  );

  test(
    'a folder import keeps sub-directories and stages every document',
    () async {
      final stager = FakeDocumentStager(
        sandbox: sandbox,
        tree: 'content://tree/travel',
        videos: const [
          FolderVideo(
            uri: 'content://doc/1',
            name: 'a.mp4',
            sizeBytes: 8,
            relativePath: '',
          ),
          FolderVideo(
            uri: 'content://doc/2',
            name: 'b.mp4',
            sizeBytes: 12,
            relativePath: '第一天',
          ),
          FolderVideo(
            uri: 'content://doc/3',
            name: 'c.mp4',
            sizeBytes: 8,
            relativePath: '第一天/傍晚',
          ),
        ],
      );
      final engine = buildEngine(concurrency: 2, documents: stager);
      addTearDown(engine.dispose);
      engine.onAuthenticated();

      final result = await engine.enqueueFolder(sourceId: 's1');

      expect(result.total, 3);
      expect(result.nested, 2);
      expect(stager.pickCount, 1);

      final rows = await store.queue();
      expect(rows.map((row) => row.relativePath), ['', '第一天', '第一天/傍晚']);
      expect(
        rows.every((row) => row.sourcePath.startsWith('content://')),
        isTrue,
      );
      // Sizes come from the SAF listing so the batch total is known immediately.
      expect(engine.batch!.bytesTotal, 28);

      await waitFor(
        () => stager.staged.length == 3,
        description: 'every document staged through the bridge',
      );
      await waitFor(
        () => engine.state.where((task) => task.received).length == 3,
        description: 'folder contents handed off',
      );
      expect(engine.batch!.uploaded, 3);
    },
  );

  test('folder import reports an unsupported platform clearly', () async {
    final engine = buildEngine(
      documents: FakeDocumentStager(sandbox: sandbox, supported: false),
    );
    addTearDown(engine.dispose);

    await expectLater(
      engine.enqueueFolder(sourceId: 's1'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('暂不支持整文件夹上传'),
        ),
      ),
    );
  });

  test('an empty folder is reported instead of queuing nothing', () async {
    final engine = buildEngine(
      documents: FakeDocumentStager(sandbox: sandbox, videos: const []),
    );
    addTearDown(engine.dispose);

    await expectLater(
      engine.enqueueFolder(sourceId: 's1'),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('没有可上传的视频'),
        ),
      ),
    );
  });

  test('an expired session keeps the task queued for a re-login', () async {
    await seedRow();
    api.authFailure = true;
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.error == '登录已失效，请重新登录。'),
      description: 'auth failure noted',
    );

    final row = (await store.row('k1'))!;
    expect(
      row.status,
      'queued',
      reason: 'a re-login must resume instead of asking the user to retry',
    );
    expect(api.chunkLog, isEmpty);

    api.authFailure = false;
    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.received),
      description: 'resumed after re-login',
    );
    expect(api.chunkLog.length, 3);
  });

  test('queued empty local path reopens the original content URI', () async {
    const uri =
        'content://com.android.providers.media.documents/document/video%3A72721';
    await store.save(
      UploadEntriesCompanion.insert(
        key: 'content-recovery',
        sourceId: 's1',
        filename: '4301(0).mp4',
        sizeBytes: 8,
        sourcePath: const Value(uri),
        localPath: const Value(''),
      ),
    );
    final documents = FakeDocumentStager(sandbox: sandbox);
    final engine = buildEngine(documents: documents);
    addTearDown(engine.dispose);
    engine.onAuthenticated();
    await waitFor(() => engine.state.any((t) => t.received));
    expect(documents.staged, ['content-recovery|$uri']);
    expect(api.completeCount, 1);
  });

  test(
    'one unreadable selection does not abort later files or lose target context',
    () async {
      final good = await writePayload(sandbox, 'good.mp4', 8);
      final engine = buildEngine();
      addTearDown(engine.dispose);
      await engine.setConnectivity(false);
      final target = <String, dynamic>{
        'collection_id': 'c1',
        'collection_parent_id': 'nested',
      };
      await engine.enqueueCandidates(
        [
          UploadCandidate(
            filename: 'missing.mp4',
            file: FakePlatformFile(
              '${sandbox.path}/missing.mp4',
              name: 'missing.mp4',
            ),
          ),
          UploadCandidate(
            filename: 'good.mp4',
            sourcePath: good.path,
            declaredSize: 8,
          ),
        ],
        sourceId: 's1',
        target: target,
      );
      target['collection_parent_id'] = 'elsewhere';
      final rows = await database.uploadQueue();
      expect(rows, hasLength(2));
      expect(
        rows.singleWhere((r) => r.filename == 'missing.mp4').status,
        'failed',
      );
      final valid = rows.singleWhere((r) => r.filename == 'good.mp4');
      expect(
        (await store.targetFor(valid.key))['collection_parent_id'],
        'nested',
      );
      engine.onAuthenticated();
      await engine.setConnectivity(true);
      await waitFor(
        () => engine.state.any((t) => t.filename == 'good.mp4' && t.received),
      );
    },
  );

  test('a row whose source vanished asks for a re-selection', () async {
    await store.save(
      UploadEntriesCompanion.insert(
        key: 'k1',
        sourceId: 's1',
        filename: 'gone.mp4',
        sizeBytes: 12,
        sourcePath: Value('${sandbox.path}${Platform.pathSeparator}nope.mp4'),
        status: const Value('queued'),
      ),
    );
    final engine = buildEngine();
    addTearDown(engine.dispose);

    engine.onAuthenticated();
    await waitFor(
      () => engine.state.any((task) => task.requiresReselect),
      description: 're-selection request',
    );

    expect(api.createCount, 0, reason: 'nothing is sent without a payload');
    expect(api.chunkLog, isEmpty);
  });
}
