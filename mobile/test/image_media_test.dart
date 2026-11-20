import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/models.dart';

void main() {
  test(
    'HEIC image retains type and preview across cache and favorite changes',
    () {
      final image = VideoRecord.fromJson({
        'id': 'photo',
        'media_type': 'image',
        'mime_type': 'image/heic',
        'image_format': 'HEIC',
        'preview_url': '/api/v1/media/photo/preview',
        'duration_ms': null,
        'playback_url': null,
        'width': 4032,
        'height': 3024,
      });
      final restored = VideoRecord.fromJson(
        image.copyWith(favorited: true).toJson(),
      );
      expect(restored.isImage, isTrue);
      expect(restored.mimeType, 'image/heic');
      expect(restored.imageFormat, 'HEIC');
      expect(restored.previewUrl, '/api/v1/media/photo/preview');
      expect(restored.playbackUrl, isNull);
      expect(restored.toJson()['duration_ms'], isNull);
      expect(restored.favorited, isTrue);
    },
  );
  test('legacy video defaults remain compatible', () {
    final video = VideoRecord.fromJson({'id': 'v', 'duration_ms': 1200});
    expect(video.isImage, isFalse);
    expect(video.durationMs, 1200);
  });
  test('image search result uses authenticated preview and media identity', () {
    final hit = SearchHit.fromJson({
      'video_id': 'photo',
      'media_type': 'image',
      'preview_url': '/api/v1/media/photo/preview',
      'timestamp_ms': null,
    });
    expect(hit.video.isImage, isTrue);
    expect(hit.video.id, 'photo');
    expect(hit.thumbnailUrl, '/api/v1/media/photo/preview');
  });
  test('images are excluded from continue watching', () {
    final feed = HomeFeed.fromJson({
      'continue_watching': [
        {'id': 'photo', 'media_type': 'image'},
        {'id': 'movie'},
      ],
    });
    expect(feed.continueWatching.map((item) => item.id), ['movie']);
  });
}
