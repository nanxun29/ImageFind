import 'api.dart';
import 'models.dart';

class BulkCoverResult {
  int saved = 0, skipped = 0;
  final failed = <String>{};
}

/// At most two cover jobs run at once. Existing covers change only after a save.
Future<BulkCoverResult> setFirstPeopleCovers(
  ImageFindApi api,
  Iterable<String> videoIds, {
  void Function(int done, int total)? onProgress,
  Future<void> Function(Duration)? delay,
}) async {
  final ids = videoIds.toSet().toList();
  final result = BulkCoverResult();
  final wait = delay ?? Future<void>.delayed;
  var next = 0, done = 0;
  Future<void> worker() async {
    while (next < ids.length) {
      final id = ids[next++];
      try {
        final candidates = asJsonList(
          (await api.getMap(
            'videos/$id/cover/candidates',
            query: {'limit': 1, 'after_ms': -1},
          ))['items'],
        );
        if (candidates.isEmpty) {
          result.skipped++;
        } else {
          final submitted = await api.setVideoCover(
            id,
            frameId: '${candidates.first['frame_id']}',
          );
          final jobId = submitted['job_id'];
          if (jobId is! String || jobId.isEmpty)
            throw const ApiException('封面保存失败');
          while (true) {
            final job = await api.getMap('jobs/$jobId');
            if (job['status'] == 'completed') {
              result.saved++;
              break;
            }
            if (job['status'] == 'failed' || job['status'] == 'cancelled') {
              throw const ApiException('封面保存失败');
            }
            await wait(const Duration(seconds: 1));
          }
        }
      } catch (_) {
        result.failed.add(id);
      }
      onProgress?.call(++done, ids.length);
    }
  }

  await Future.wait([worker(), worker()]);
  api.catalogMemory.invalidate((key) => !key.startsWith('preferences?'));
  return result;
}
