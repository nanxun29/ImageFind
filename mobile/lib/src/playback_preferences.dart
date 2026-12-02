import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PlaybackPreferences extends StateNotifier<Map<String, dynamic>> {
  PlaybackPreferences() : super(defaults) {
    unawaited(_load());
  }
  static const defaults = <String, dynamic>{
    'autoplay': true,
    'network': 'wifi',
    'background': false,
    'preload': 'opening',
    'cacheMiB': 512,
  };
  final _changed = <String>{};
  Future<void> _load() async {
    final raw = (await SharedPreferences.getInstance()).getString(
      'playback-preferences-v1',
    );
    if (!mounted || raw == null) return;
    try {
      final saved = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      state = {
        ...defaults,
        ...saved,
        for (final key in _changed) key: state[key],
      };
    } catch (_) {
      /* Keep defaults for unreadable old preferences. */
    }
  }

  Future<void> set(String key, dynamic value) async {
    _changed.add(key);
    state = {...state, key: value};
    await (await SharedPreferences.getInstance()).setString(
      'playback-preferences-v1',
      jsonEncode(state),
    );
  }
}

final playbackPreferencesProvider =
    StateNotifierProvider<PlaybackPreferences, Map<String, dynamic>>(
      (ref) => PlaybackPreferences(),
    );
