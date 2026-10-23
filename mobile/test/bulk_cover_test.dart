import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/bulk_cover.dart';

class CoverApi extends ImageFindApi {
  CoverApi() : super(const FlutterSecureStorage());
  final chosen = <String, String>{};
  int active = 0, maximum = 0;
  @override
  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    if (path.startsWith('jobs/')) {
      active--;
      return {'status': path.endsWith('failed') ? 'failed' : 'completed'};
    }
    expect(query, {'limit': 1, 'after_ms': -1});
    return {
      'items': path.contains('/empty/')
          ? []
          : [
              {'frame_id': 'first', 'timestamp_ms': 1000},
            ],
    };
  }

  @override
  Future<Map<String, dynamic>> setVideoCover(
    String videoId, {
    int? timestampMs,
    String? imagePath,
    Uint8List? imageBytes,
    String? frameId,
  }) async {
    active++;
    if (active > maximum) maximum = active;
    chosen[videoId] = frameId!;
    return {'job_id': videoId};
  }
}

void main() {
  test(
    'first people cover skips empty videos, retains failed IDs and bounds work',
    () async {
      final api = CoverApi();
      final progress = <int>[];
      final result = await setFirstPeopleCovers(
        api,
        ['one', 'empty', 'two', 'failed', 'one'],
        onProgress: (done, total) {
          expect(total, 4);
          progress.add(done);
        },
      );
      expect(result.saved, 2);
      expect(result.skipped, 1);
      expect(result.failed, {'failed'});
      expect(api.chosen, {'one': 'first', 'two': 'first', 'failed': 'first'});
      expect(api.maximum, lessThanOrEqualTo(2));
      expect(progress, [1, 2, 3, 4]);
    },
  );
}
