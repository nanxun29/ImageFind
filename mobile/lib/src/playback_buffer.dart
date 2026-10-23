/// Current contiguous buffer toward resuming playback, not whole-file progress.
int playbackBufferPercent(
  Duration position,
  Duration duration,
  Duration buffered,
) {
  final remaining = duration > Duration.zero
      ? (duration - position).inMilliseconds
      : 3000;
  if (remaining <= 0) return 0;
  final target = remaining.clamp(1, 3000);
  return (((buffered - position).inMilliseconds.clamp(0, 1 << 40) / target) *
          100)
      .floor()
      .clamp(0, 99);
}
