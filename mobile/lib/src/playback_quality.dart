import 'dart:async';
import 'api.dart';

class PlaybackQualitySession {
  PlaybackQualitySession(this.data);
  Map<String, dynamic> data;
  String get id => '${data['session_id']}';
  String get quality => '${data['quality']}';
  String get status => '${data['status']}';
  int get startMs => (data['source_start_ms'] as num?)?.toInt() ?? 0;
  int get endMs => (data['source_end_ms'] as num?)?.toInt() ?? 0;
  int get durationMs => (data['duration_ms'] as num?)?.toInt() ?? 0;
}

class PlaybackQualityCancelled implements Exception {}

/// Own all leases, including late creation responses after page disposal.
class PlaybackQualityClient {
  PlaybackQualityClient(this.api) {
    _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) => _renew());
  }
  final ImageFindApi api;
  late final Timer _heartbeat;
  final _held = <String, PlaybackQualitySession>{};
  int _generation = 0;
  bool _closed = false, _renewing = false;
  PlaybackQualitySession? active;
  int cancelPending() {
    final next = ++_generation;
    for (final id in _held.keys.toList()) {
      if (id != active?.id) unawaited(release(id));
    }
    return next;
  }

  bool current(int ticket) => !_closed && ticket == _generation;
  Future<PlaybackQualitySession> prepare(
    String videoId,
    String quality,
    int positionMs,
    int ticket,
  ) async {
    final session = PlaybackQualitySession(
      await api.postMap(
        quality == 'compatible'
            ? 'videos/$videoId/preview'
            : 'videos/$videoId/playback-sessions',
        data: {
          if (quality != 'compatible') 'quality': quality,
          if (quality == 'compatible') 'wait_ready': false,
          'start_ms': positionMs,
        },
      ),
    );
    _held[session.id] = session;
    try {
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      while (current(ticket) && session.status != 'ready') {
        if (session.status == 'failed')
          throw ApiException('${session.data['error'] ?? '画质准备失败'}');
        if (DateTime.now().isAfter(deadline))
          throw const ApiException('画质准备超时，请重试');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (!current(ticket)) break;
        session.data = await api.getMap('playback-sessions/${session.id}');
      }
      if (!current(ticket)) throw PlaybackQualityCancelled();
      return session;
    } catch (_) {
      await release(session.id);
      rethrow;
    }
  }

  Future<void> _renew() async {
    if (_closed || _renewing) return;
    _renewing = true;
    try {
      for (final session in _held.values.toList()) {
        try {
          session.data = await api.getMap('playback-sessions/${session.id}');
        } catch (_) {}
      }
    } finally {
      _renewing = false;
    }
  }

  Future<void> release(String id) async {
    _held.remove(id);
    try {
      await api.delete('playback-sessions/$id');
    } catch (_) {}
  }

  Future<void> close() async {
    _closed = true;
    _generation++;
    _heartbeat.cancel();
    await Future.wait(_held.keys.toList().map(release));
  }
}
