/// Position events may arrive before the decoder has finished buffering.
bool playbackSeekSettled({
  required Duration target,
  required Duration position,
  required Duration duration,
  required bool buffering,
  required bool completed,
}) {
  if (buffering) return false;
  if ((position - target).inMilliseconds.abs() <= 1000) return true;
  return completed &&
      duration > Duration.zero &&
      target >= duration - const Duration(seconds: 1);
}
