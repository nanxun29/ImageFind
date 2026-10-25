import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/models.dart';
import 'package:imagefind_mobile/src/playback_resume.dart';

void main() {
  test('resume respects explicit zero, completion and media endpoints', () {
    int resume({int? requested, int saved = 42000, bool completed = false}) =>
        playbackResumeMs(
          requestedMs: requested,
          savedMs: saved,
          completed: completed,
          durationMs: 120000,
        );
    expect(resume(), 42000);
    expect(resume(requested: 0), 0);
    expect(resume(requested: 10000, completed: true), 10000);
    expect(resume(completed: true), 0);
    expect(resume(saved: 120000), 0);
    expect(resume(saved: -1), 0);
  });

  test('video state accepts API integers and cached booleans', () {
    for (final value in [true, 1]) {
      final video = VideoRecord.fromJson({
        'id': 'v',
        'favorited': value,
        'completed': value,
        'progress_ms': 42000,
      });
      expect(video.favorited, isTrue);
      expect(video.completed, isTrue);
      expect(VideoRecord.fromJson(video.toJson()).progressMs, 42000);
    }
    for (final value in [false, 0, null]) {
      final video = VideoRecord.fromJson({
        'favorited': value,
        'completed': value,
      });
      expect(video.favorited, isFalse);
      expect(video.completed, isFalse);
    }
  });
}
