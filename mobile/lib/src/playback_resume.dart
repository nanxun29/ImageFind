/// Explicit navigation wins over resume state, including a request for 0 ms.
int playbackResumeMs({
  int? requestedMs,
  required int savedMs,
  required bool completed,
  required int durationMs,
}) {
  final position = requestedMs ?? (completed ? 0 : savedMs);
  if (position < 0 || (durationMs > 0 && position >= durationMs)) return 0;
  return position;
}
