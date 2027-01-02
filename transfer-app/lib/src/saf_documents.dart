import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One video found under a picked folder.
class FolderVideo {
  const FolderVideo({
    required this.uri,
    required this.name,
    required this.sizeBytes,
    required this.relativePath,
  });

  /// Storage Access Framework document uri.
  final String uri;
  final String name;
  final int sizeBytes;

  /// Directory under the picked root, `/`-separated; empty at the top level.
  final String relativePath;
}

/// Reads a folder the user picked, and copies its videos into app staging.
///
/// Android grants per-tree read access without any storage permission, which is
/// the only way to walk a user's folder on a modern device; the copy itself is
/// done natively so a multi-GB film never crosses the method channel.
abstract interface class DocumentStager {
  /// False on platforms without the folder bridge (notably iOS today).
  bool get isSupported;

  /// Opens the system folder picker; `null` when the user cancelled.
  Future<String?> pickDirectory();

  /// Every video under [treeUri], recursively, with its relative directory.
  Future<List<FolderVideo>> listVideos(String treeUri);

  /// Copies one document into the app's staging directory for [key].
  Future<String> stage({
    required String key,
    required String uri,
    required String filename,
  });
}

/// Method-channel implementation backed by the Android SAF bridge.
class PlatformDocumentStager implements DocumentStager {
  PlatformDocumentStager({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('imagefind/saf');

  final MethodChannel _channel;
  Future<void> cancel(String key) async {
    try {
      await _channel.invokeMethod<void>('cancelStage', {'key': key});
    } on MissingPluginException {
      /* Older native host. */
    }
  }

  bool? _supported;

  @override
  bool get isSupported => _supported ?? false;

  /// Resolves platform support once, without throwing on hosts without it.
  Future<bool> resolveSupport() async {
    if (_supported != null) return _supported!;
    try {
      _supported = await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      _supported = false;
    } on PlatformException {
      _supported = false;
    }
    debugPrint('[if-upload] saf folder support=${_supported!}');
    return _supported!;
  }

  Future<List<FolderVideo>?> pickVideos({
    bool fromFiles = false,
    bool compatible = false,
  }) async {
    final rows = await _channel.invokeListMethod<dynamic>(
      fromFiles
          ? 'pickVideoFiles'
          : compatible
          ? 'pickCompatibleVideos'
          : 'pickGalleryVideos',
    );
    if (rows == null) return null;
    return [
      for (final row in rows)
        FolderVideo(
          uri: '${row['uri']}',
          name: '${row['name']}',
          sizeBytes: (row['size'] as num?)?.toInt() ?? 0,
          relativePath: '',
        ),
    ];
  }

  Future<ReadableDocument?> openDocument(String uri) async {
    final value = await _channel.invokeMapMethod<String, dynamic>(
      'openDocument',
      {'uri': uri},
    );
    if (value == null) return null;
    final path = value['path']?.toString() ?? '';
    final size = (value['size'] as num?)?.toInt() ?? 0;
    if (path.isEmpty || size <= 0 || value['handle'] == null) {
      if (value['handle'] != null)
        await _channel.invokeMethod<void>('closeDocument', {
          'handle': value['handle'],
        });
      return null;
    }
    return ReadableDocument(path, size, () async {
      await _channel.invokeMethod<void>('closeDocument', {
        'handle': value['handle'],
      });
    }, identity: value['identity'] as String?);
  }

  @override
  Future<String?> pickDirectory() async {
    if (!isSupported) return null;
    // A folder picker result is lost if the activity is recreated while it is
    // open; fail instead of leaving the caller spinning forever.
    return _channel
        .invokeMethod<String>('pickDirectory')
        .timeout(const Duration(minutes: 5));
  }

  @override
  Future<List<FolderVideo>> listVideos(
    String treeUri, {
    void Function(int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!isSupported) return const [];
    final rows = <dynamic>[];
    String? scanId;
    try {
      while (true) {
        if (isCancelled?.call() == true) return [];
        final batch = await _channel.invokeMapMethod<String, dynamic>(
          'listVideoBatch',
          {if (scanId == null) 'treeUri': treeUri, 'scanId': ?scanId},
        );
        if (batch == null) throw MissingPluginException();
        scanId = batch['scanId'] as String?;
        rows.addAll(batch['items'] as List? ?? []);
        onProgress?.call(rows.length);
        if (batch['done'] == true) break;
        await Future<void>.delayed(Duration.zero);
      }
    } on MissingPluginException {
      rows.addAll(
        await _channel.invokeListMethod<dynamic>('listVideos', {
              'treeUri': treeUri,
            }) ??
            [],
      );
    } finally {
      if (scanId != null)
        await _channel.invokeMethod<void>('closeVideoScan', {'scanId': scanId});
    }
    return [
      for (final row in rows)
        if (row is Map)
          FolderVideo(
            uri: '${row['uri'] ?? ''}',
            name: '${row['name'] ?? ''}',
            sizeBytes: row['size'] is int
                ? row['size'] as int
                : int.tryParse('${row['size']}') ?? 0,
            relativePath: '${row['relativePath'] ?? ''}',
          ),
    ].where((video) => video.uri.isNotEmpty && video.name.isNotEmpty).toList();
  }

  @override
  Future<String> stage({
    required String key,
    required String uri,
    required String filename,
    int? requiredSpace,
    String? destinationPath,
  }) async {
    final path = await _channel.invokeMethod<String>('stageDocument', {
      'key': key,
      'uri': uri,
      'filename': filename,
      'requiredSpace': ?requiredSpace,
      'destinationPath': ?destinationPath,
    });
    if (path == null || path.isEmpty) {
      throw const DocumentStageException('本机无法复制所选文件到暂存目录。');
    }
    return path;
  }
}

class DocumentStageException implements Exception {
  const DocumentStageException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ReadableDocument {
  ReadableDocument(this.path, this.sizeBytes, this.close, {this.identity});
  final String? identity;
  final String path;
  final int sizeBytes;
  final Future<void> Function() close;
}
