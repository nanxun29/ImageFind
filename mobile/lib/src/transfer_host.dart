import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'upload_api.dart';

/// UI engines never execute Android transfers. The native scheduler owns the
/// one headless engine, including when the Activity is destroyed.
class AndroidTransferHost {
  AndroidTransferHost._();
  static final instance = AndroidTransferHost._();
  static bool get supported => Platform.isAndroid;
  static const channel = MethodChannel('imagefind/transfers');
  final changes = StreamController<Map<String, dynamic>>.broadcast();
  final opens = StreamController<void>.broadcast();
  bool _initialized = false;
  bool defaultCellular = false;
  Map<String, dynamic> snapshot = const {};

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'progress') {
        snapshot = Map<String, dynamic>.from(call.arguments as Map);
        changes.add(snapshot);
      } else if (call.method == 'openTransfers') {
        opens.add(null);
      }
    });
    final settings = await channel.invokeMapMethod<String, dynamic>('settings');
    defaultCellular = settings?['cellular'] == true;
    snapshot = await channel.invokeMapMethod<String, dynamic>('snapshot') ?? {};
    if (settings?['openTransfers'] == true) opens.add(null);
  }

  Future<void> bind(ImageFindApi api) async {
    await initialize();
    await channel.invokeMethod<void>('bind', api.transferSession);
  }

  Future<void> command(
    String action, {
    String? kind,
    String? key,
    Map<String, dynamic>? extra,
  }) async {
    await initialize();
    await channel.invokeMethod<void>('command', {
      'action': action,
      'kind': kind,
      'key': key,
      ...?extra,
    });
  }

  Future<void> schedule() async {
    await initialize();
    await channel.invokeMethod<void>('schedule');
    await const MethodChannel(
      'imagefind/transfer_permissions',
    ).invokeMethod<void>('notifications');
  }

  Future<Map<String, dynamic>> queryTasks({
    String kind = 'upload',
    String filter = 'all',
    int offset = 0,
  }) async {
    await initialize();
    return await channel.invokeMapMethod<String, dynamic>('command', {
          'action': 'queryTasks',
          'kind': kind,
          'filter': filter,
          'offset': offset,
          'limit': 100,
        }) ??
        {};
  }

  Future<void> setDefaultCellular(bool allowed) async {
    await initialize();
    await channel.invokeMethod<void>('setDefaultCellular', allowed);
    defaultCellular = allowed;
  }

  Future<void> reportPlayback(int owner, bool playing) async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>('playback', {
        'owner': owner,
        'playing': playing,
      });
    } on PlatformException {
      // Playback can continue when the transfer service is unavailable.
    } on MissingPluginException {
      // Desktop and test hosts may lack the Android bridge.
    }
  }
}

/// A shared, cancellable permit budget for uploads AND downloads. Waiting
/// tasks do not own file handles or sockets. Only the headless engine uses it.
class TransferPermits {
  TransferPermits([this._limit = 2]);
  int _limit;
  int active = 0;
  final Queue<Completer<void>> _waiters = Queue();

  void setLimit(int limit) {
    _limit = limit;
    _admit();
  }

  void _admit() {
    while (active < _limit && _waiters.isNotEmpty) {
      active++;
      _waiters.removeFirst().complete();
    }
  }

  Future<void Function()> acquire(UploadCancellationToken token) async {
    if (token.isCancelled) throw const UploadPaused();
    if (active >= _limit) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      token.onCancel(() {
        if (_waiters.remove(waiter) && !waiter.isCompleted) {
          waiter.completeError(const UploadPaused());
        }
      });
      await waiter.future;
    } else {
      active++;
    }
    var released = false;
    void release() {
      if (released) return;
      released = true;
      active--;
      _admit();
    }

    if (token.isCancelled) {
      release();
      throw const UploadPaused();
    }
    return release;
  }
}

/// Authentication and network policy always take precedence over scheduler state.
String? transferBlockingReason({
  required bool authenticated,
  required bool connected,
  required bool wifi,
  required bool cellular,
  required bool leased,
  required String schedulerReason,
}) {
  if (!authenticated) return 'login_required';
  if (!connected) return 'offline';
  if (!wifi && !cellular) return 'waiting_wifi';
  if (leased) return null;
  return {'schedule_failed', 'system_interrupted'}.contains(schedulerReason)
      ? schedulerReason
      : 'waiting_system';
}

final transferSnapshotProvider = StreamProvider<Map<String, dynamic>>((
  ref,
) async* {
  if (!AndroidTransferHost.supported) return;
  final host = AndroidTransferHost.instance;
  await host.initialize();
  yield host.snapshot;
  yield* host.changes.stream;
});
