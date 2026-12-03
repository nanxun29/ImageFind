import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/models.dart';

void main() {
  test(
    'collection identity survives caching and old name-only arrays remain readable',
    () {
      final video = VideoRecord.fromJson({
        'id': 'v',
        'collections': [
          {'id': 'c', 'name': '合集'},
        ],
      });
      expect(video.collectionId, 'c');
      expect(VideoRecord.fromJson(video.toJson()).collectionId, 'c');
      expect(
        VideoRecord.fromJson({
          'id': 'old',
          'collections': ['旧合集名称'],
        }).collectionId,
        isNull,
      );
    },
  );
  test('queue retains its source, ordering and a snapshot of local paths', () {
    const first = VideoRecord(id: 'first', title: '一', durationMs: 0),
        next = VideoRecord(id: 'next', title: '二', durationMs: 0);
    final items = [first, next], paths = {'first': '/local/first.mp4'};
    final queue = PlaybackListEntry(
      first,
      items,
      origin: 'uploads',
      localSources: paths,
    );
    items.clear();
    paths.clear();
    expect(queue.origin, 'uploads');
    expect(queue.videos.map((v) => v.id), ['first', 'next']);
    expect(queue.localSources['first'], '/local/first.mp4');
    expect(() => queue.localSources.clear(), throwsUnsupportedError);
  });
}
