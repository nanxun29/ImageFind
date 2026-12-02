import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/playback_seek.dart';

void main() {
  bool settled({
    bool buffering = false,
    bool completed = false,
    int position = 10000,
    int target = 10000,
  }) => playbackSeekSettled(
    target: Duration(milliseconds: target),
    position: Duration(milliseconds: position),
    duration: const Duration(seconds: 60),
    buffering: buffering,
    completed: completed,
  );
  test('position arriving during buffering does not finish the seek', () {
    expect(settled(buffering: true), isFalse);
    expect(settled(), isTrue);
  });
  test('stale positions cannot finish the latest seek', () {
    expect(settled(position: 1000), isFalse);
  });
  test('paused landing and completed end-of-file are accepted', () {
    expect(settled(position: 10500), isTrue);
    expect(settled(position: 60000, target: 59999, completed: true), isTrue);
  });
}
