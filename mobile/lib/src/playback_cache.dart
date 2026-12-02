import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Temporary byte ranges, never a completed offline download. Encrypted
/// transports use this below decryption, so only ciphertext reaches disk.
class PlaybackRangeCache {
  PlaybackRangeCache(
    this.directory,
    this.size, {
    this.limitBytes = 32 * 1024 * 1024,
  });
  final Directory directory;
  final int size;
  final int limitBytes;
  static const blockSize = 1024 * 1024;
  final _pending = <int, Future<Uint8List>>{};

  /// Check the current source before sharing ranges across decoder sessions.
  /// This metadata contains no URL, credentials or decryption material.
  Future<void> validateVersion(
    String? etag,
    String? modified,
    String? hash,
  ) async {
    await directory.create(recursive: true);
    final version = jsonEncode([size, etag, modified, hash]);
    final metadata = File('${directory.path}/version.json');
    final reusable = etag != null || modified != null || hash != null;
    if (!reusable ||
        !await metadata.exists() ||
        await metadata.readAsString() != version) {
      await for (final entry in directory.list()) {
        if (entry is File && entry.path.endsWith('.range'))
          await entry.delete();
      }
    }
    await metadata.writeAsString(version, flush: true);
  }

  Future<Uint8List> read(
    int start,
    int end,
    Future<Uint8List> Function(int, int) fetch,
  ) async {
    if (start < 0 || end < start || end >= size)
      throw const FormatException('Invalid playback range');
    try {
      await directory.create(recursive: true);
    } on FileSystemException {
      return fetch(start, end);
    }
    final output = BytesBuilder(copy: false);
    for (var offset = start; offset <= end;) {
      final index = offset ~/ blockSize;
      final blockStart = index * blockSize;
      final blockEnd = min(size - 1, blockStart + blockSize - 1);
      final existing = _pending[index];
      final future =
          existing ??
          (_pending[index] = _block(index, blockStart, blockEnd, fetch));
      late Uint8List block;
      try {
        block = await future;
      } finally {
        if (identical(_pending[index], future)) _pending.remove(index);
      }
      final until = min(end, blockEnd);
      output.add(
        Uint8List.sublistView(
          block,
          offset - blockStart,
          until - blockStart + 1,
        ),
      );
      offset = until + 1;
    }
    return output.takeBytes();
  }

  Future<Uint8List> _block(
    int index,
    int start,
    int end,
    Future<Uint8List> Function(int, int) fetch,
  ) async {
    final file = File('${directory.path}/$index.range');
    try {
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        if (bytes.length == end - start + 1) return bytes;
        await file.delete();
      }
    } on FileSystemException {
      /* Cache eviction may race with a decoder read. */
    }
    final bytes = await fetch(start, end);
    if (bytes.length != end - start + 1)
      throw const FormatException('Incomplete playback cache block');
    if (start >= limitBytes && end < size - blockSize) return bytes;
    final temporary = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      if (!await file.exists()) await temporary.rename(file.path);
    } on FileSystemException {
      /* A full temporary volume must not stop playback. */
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on FileSystemException {
        /* Temporary cache cleanup is best effort. */
      }
    }
    return bytes;
  }

  static Future<int> prune(
    Directory root,
    int budget, {
    Set<String> keep = const {},
  }) async {
    if (!await root.exists()) return 0;
    final entries = <(Directory, DateTime, int)>[];
    var total = 0;
    await for (final item in root.list()) {
      if (item is! Directory) continue;
      var bytes = 0;
      await for (final child in item.list(recursive: true)) {
        if (child is File) bytes += await child.length();
      }
      total += bytes;
      entries.add((item, (await item.stat()).modified, bytes));
    }
    entries.sort((a, b) => a.$2.compareTo(b.$2));
    for (final entry in entries) {
      if (total <= budget) break;
      if (keep.contains(entry.$1.path)) continue;
      await entry.$1.delete(recursive: true);
      total -= entry.$3;
    }
    return total;
  }
}

/// A stable local URL shares prepared ranges with the actual decoder. The
/// reader preserves upstream authentication, Range validation and renewal.
class CachedPlaybackStream {
  CachedPlaybackStream._(this._server, this._closeReader);
  final HttpServer _server;
  final void Function() _closeReader;
  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}/media');
  static Future<CachedPlaybackStream> start({
    required int size,
    required String contentType,
    required Future<Uint8List> Function(int, int) read,
    required void Function() closeReader,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final session = CachedPlaybackStream._(server, closeReader);
    unawaited(() async {
      await for (final request in server) {
        unawaited(_respond(request, size, contentType, read));
      }
    }());
    return session;
  }

  static Future<void> _respond(
    HttpRequest request,
    int size,
    String contentType,
    Future<Uint8List> Function(int, int) read,
  ) async {
    final response = request.response;
    try {
      if (request.uri.path != '/media' ||
          !{'GET', 'HEAD'}.contains(request.method)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      var start = 0, end = size - 1;
      final raw = request.headers.value(HttpHeaders.rangeHeader);
      if (raw != null) {
        final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(raw);
        if (match == null) throw const FormatException();
        if (match[1]!.isEmpty) {
          start = max(0, size - int.parse(match[2]!));
        } else {
          start = int.parse(match[1]!);
          if (match[2]!.isNotEmpty) end = min(end, int.parse(match[2]!));
        }
        if (start < 0 || start > end || start >= size)
          throw const FormatException();
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$size',
        );
      }
      response.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, contentType)
        ..set(HttpHeaders.contentLengthHeader, end - start + 1);
      if (request.method == 'HEAD') return;
      for (var cursor = start; cursor <= end; cursor += 512 * 1024) {
        response.add(await read(cursor, min(end, cursor + 512 * 1024 - 1)));
        await response.flush();
      }
    } on FormatException {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
    } catch (_) {
      /* The decoder may close a range deliberately during seek. */
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    _closeReader();
    await _server.close(force: true);
  }
}
