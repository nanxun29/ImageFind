import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:imagefind_transfer/src/worker.dart';
import 'package:imagefind_transfer/src/queue_store.dart';
import 'package:imagefind_transfer/src/upload_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late QueueStore store;
  late TransferWorker worker;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    store = QueueStore(sqlite3.openInMemory());
    worker = TransferWorker(store)..closed = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(workerChannel, (_) async => null);
  });
  tearDown(() => store.close());
  test(
    'successful retry reawakens partial parent without committing its move',
    () {
      store.put({
        'id': 'batch',
        'kind': 'file',
        'status': 'partial_failed',
        'move': true,
        'error': 'old failure',
        'failed_children': 1,
      });
      store.put({
        'id': 'child',
        'file_parent': 'batch',
        'status': 'registered',
        'organization_status': 'completed',
      });
      worker.reconcileParents();
      final parent = store.get('batch')!;
      expect(parent['status'], 'queued');
      expect(parent['failed_children'], 0);
      expect(parent.containsKey('error'), false);
      expect(parent['file_group_completed'], isNot(true));
      for (final state in ['paused', 'cancelled', 'deleting']) {
        store.put({...parent, 'status': state});
        worker.reconcileParents();
        expect(store.get('batch')!['status'], state);
      }
    },
  );
  test(
    'partial group history cannot clear while children run or await registration',
    () {
      store.put({'id': 'batch', 'kind': 'file', 'status': 'partial_failed'});
      store.put({'id': 'bad', 'file_parent': 'batch', 'status': 'failed'});
      store.put({
        'id': 'good',
        'file_parent': 'batch',
        'status': 'registered',
        'organization_status': 'pending',
      });
      expect(worker.clearableHistoryGroup(store.get('batch')!), false);
      store.put({
        'id': 'good',
        'file_parent': 'batch',
        'status': 'registered',
        'organization_status': 'completed',
      });
      expect(worker.clearableHistoryGroup(store.get('batch')!), true);
      store.put({'id': 'good', 'file_parent': 'batch', 'status': 'uploading'});
      expect(worker.clearableHistoryGroup(store.get('batch')!), false);
    },
  );
  Map<String, dynamic> row(String id, String status, {String kind = 'local'}) =>
      {
        'id': id,
        'name': id,
        'kind': kind,
        'status': status,
        'done': 7,
        'upload_id': 'session',
        'retry_at': 9999999999999,
      };
  test(
    'pause and resume all preserve progress and leave failed and terminal rows intact',
    () async {
      for (final status in [
        'uploading',
        'failed',
        'completed',
        'cancelled',
        'deleting',
      ])
        store.put(row(status, status));
      await worker.handle('command', {'action': 'pauseAll'});
      expect(store.get('uploading')!['status'], 'paused');
      expect(store.get('failed')!['status'], 'failed');
      await worker.handle('command', {'action': 'resumeAll'});
      final resumed = store.get('uploading')!;
      expect(resumed['status'], 'queued');
      expect(resumed['done'], 7);
      expect(resumed['upload_id'], 'session');
      expect(resumed.containsKey('retry_at'), false);
      for (final status in ['failed', 'completed', 'cancelled', 'deleting'])
        expect(store.get(status)!['status'], status);
    },
  );
  test(
    'immediate resume waits for the cancelling run and survives stale saves',
    () async {
      store.put(row('a', 'uploading'));
      final token = UploadCancellationToken();
      worker.running['a'] = token;
      await worker.handle('command', {'action': 'pauseAll'});
      expect(token.isCancelled, true);
      await worker.handle('command', {'action': 'resumeAll'});
      expect(store.get('a')!['status'], 'paused');
      worker.save(row('a', 'uploading'), status: 'registered');
      expect(store.get('a')!['resume_pending'], true);
      await worker.finishRun('a', token);
      expect(store.get('a')!['status'], 'queued');
      expect(worker.running, isEmpty);
    },
  );
  test('cancel wins over a pending resume', () async {
    store.put(row('a', 'paused'));
    final token = UploadCancellationToken();
    worker.running['a'] = token;
    await worker.resumeTask('a');
    final current = store.get('a')!;
    current['status'] = 'cancelled';
    store.put(current);
    await worker.finishRun('a', token);
    expect(store.get('a')!['status'], 'cancelled');
  });
  test(
    'parent resumes paused children but keeps successful and failed children',
    () async {
      store.put({
        ...row('parent', 'paused', kind: 'file'),
        'file_target': {'local': true},
      });
      for (final status in ['paused', 'failed', 'completed'])
        store.put({...row(status, status), 'file_parent': 'parent'});
      await worker.resumeTask('parent');
      expect(store.get('parent')!['status'], 'queued');
      expect(store.get('paused')!['status'], 'queued');
      expect(store.get('failed')!['status'], 'failed');
      expect(store.get('completed')!['status'], 'completed');
    },
  );
  test(
    'restart restores only persisted resume intents and preserves Wi-Fi policy',
    () async {
      store.put({
        ...row('resume', 'paused'),
        'resume_pending': true,
        'cellular': false,
      });
      store.put(row('stay', 'paused'));
      final restored = TransferWorker(store)..closed = true;
      restored.recoverPausedResumes();
      expect(store.get('resume')!['status'], 'queued');
      expect(store.get('resume')!['cellular'], false);
      expect(store.get('stay')!['status'], 'paused');
      expect(
        restored.blocked({
          'kind': 'file',
          'file_source': {'connection_id': 'sftp'},
          'file_target': {'local': true},
          'cellular': false,
        }),
        'offline',
      );
      restored.connected = true;
      expect(
        restored.blocked({
          'kind': 'file',
          'file_source': {'connection_id': 'sftp'},
          'file_target': {'local': true},
          'cellular': false,
        }),
        'waiting_wifi',
      );
    },
  );
  Map<String, dynamic> binding(String id, String source, String root) => {
    'binding_id': id,
    'source_id': source,
    'cloud_root_id': root,
    'cloud_account': '13900000000',
  };
  void credentials({
    String server = 'https://nas.test',
    Map<String, dynamic>? current,
    String account = '13900000000',
  }) {
    FlutterSecureStorage.setMockInitialValues({
      'transfer_system': jsonEncode({
        'root': server,
        'session': {
          'session_token': 's',
          'csrf_token': 'c',
          'refresh_token': 'r',
        },
      }),
      'transfer_binding': jsonEncode(
        current ?? binding('selected-new', 'selected-library', 'selected-root'),
      ),
      'transfer_cloud': jsonEncode({
        'authorization': base64Encode(utf8.encode('client:$account:token')),
        'account': 'stale-display-account',
      }),
    });
  }

  test(
    '317 original tasks resume across libraries using original bindings and current credentials',
    () async {
      credentials();
      for (var i = 0; i < 317; i++) {
        store.put({
          ...row('upload-$i', 'paused', kind: 'upload'),
          'server': 'https://nas.test/',
          ...binding('original-${i % 2}', 'library-${i % 2}', 'root-${i % 2}'),
        });
      }
      final result =
          await worker.handle('command', {'action': 'resumeAll'}) as Map;
      expect(result['skipped'], 0);
      expect(result['resumed'], 317);
      for (var i = 0; i < 317; i++) {
        final saved = store.get('upload-$i')!;
        expect(saved['status'], 'queued');
        expect(saved['done'], 7);
        expect(saved['binding_id'], 'original-${i % 2}');
        expect(saved['cloud_root_id'], 'root-${i % 2}');
      }
    },
  );
  test(
    'only exact legacy binding fills missing fields without resetting progress',
    () async {
      credentials(current: binding('original', 'library', 'root'));
      store.put({
        ...row('legacy', 'paused', kind: 'upload'),
        'server': 'https://nas.test/api/v1/',
        'binding_id': 'original',
      });
      store.put({
        ...row('unknown', 'paused', kind: 'upload'),
        'server': 'https://nas.test',
        'binding_id': 'another-original',
      });
      final result =
          await worker.handle('command', {'action': 'resumeAll'}) as Map;
      expect(result['resumed'], 1);
      expect(result['blocked_reasons'], {'binding': 1});
      expect(store.get('legacy')!['source_id'], 'library');
      expect(store.get('legacy')!['done'], 7);
      expect(store.get('unknown')!['source_id'], isNull);
      expect(store.get('unknown')!['status'], 'paused');
    },
  );
  test(
    'server and actual cloud account mismatches stay paused with distinct reasons',
    () async {
      credentials();
      store.put({
        ...row('server', 'paused', kind: 'upload'),
        'server': 'https://another.test',
        ...binding('old', 'lib', 'root'),
      });
      store.put({
        ...row('account', 'paused', kind: 'upload'),
        'server': 'https://nas.test',
        ...binding('old', 'lib', 'root'),
        'cloud_account': '13999999999',
      });
      final result =
          await worker.handle('command', {'action': 'resumeAll'}) as Map;
      expect(result['blocked_reasons'], {'server': 1, 'cloud_account': 1});
      expect(store.get('server')!['status'], 'paused');
      expect(store.get('account')!['status'], 'paused');
      expect(store.get('server')!['resume_block_reason'], contains('服务器'));
    },
  );
  test(
    'selected binding changes do not stop running tasks on the same server and account',
    () async {
      credentials();
      worker.api.root = 'https://nas.test';
      worker.cloudAccount = '13900000000';
      worker.config = binding('old', 'old-library', 'old-root');
      final token = UploadCancellationToken();
      worker.running['live'] = token;
      await worker.reload();
      expect(token.isCancelled, false);
      worker.running.clear();
    },
  );
  test(
    'collection operations do not require a cloud account and children inherit original parent context',
    () async {
      credentials();
      store.put({
        ...row('collection', 'paused', kind: 'collection'),
        'server': 'https://nas.test',
      });
      store.put({
        ...row('parent', 'paused', kind: 'archive'),
        'server': 'https://nas.test',
        ...binding('original', 'old-library', 'old-root'),
      });
      store.put({
        ...row('child', 'paused', kind: 'upload'),
        'archive_parent': 'parent',
      });
      final result =
          await worker.handle('command', {'action': 'resumeAll'}) as Map;
      expect(result['skipped'], 0);
      expect(store.get('child')!['binding_id'], 'original');
      expect(store.get('child')!['cloud_root_id'], 'old-root');
      worker.cloudAccount = '';
      expect(worker.owned(store.get('collection')!), true);
    },
  );
  test('server normalization preserves origin boundaries', () {
    expect(
      canonicalTaskServer('https://NAS.test:443/api/v1/'),
      canonicalTaskServer('https://nas.test'),
    );
    expect(
      canonicalTaskServer('http://nas.test'),
      isNot(canonicalTaskServer('https://nas.test')),
    );
    expect(
      canonicalTaskServer('https://nas.test:8443'),
      isNot(canonicalTaskServer('https://nas.test')),
    );
  });
  test('other accounts remain paused and report skipped tasks', () async {
    store.put(row('other', 'paused', kind: 'upload'));
    final result =
        await worker.handle('command', {'action': 'resumeAll'}) as Map;
    expect(result['skipped'], 1);
    expect(store.get('other')!['status'], 'paused');
  });
}
