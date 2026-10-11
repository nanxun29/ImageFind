import 'dart:convert';
import 'dart:io';

/// Sidecar is colocated with the partial payload, and remains valid across a
/// database rollback/process death. Missing or weak identity means restart;
/// length alone never proves two versions are the same file.
Future<bool> checkpointDownloadSource(
  String partialPath,
  Map<String, Object?> source,
) async {
  final sidecar = File('$partialPath.source.json');
  Map<String, dynamic>? previous;
  try {
    previous = jsonDecode(await sidecar.readAsString()) as Map<String, dynamic>;
  } on Object {
    /* Legacy/no checkpoint: safely start again. */
  }
  final strong =
      source['etag'] != null ||
      source['modified'] != null ||
      source['sha256'] != null ||
      source['nonce'] != null;
  final same =
      strong && previous != null && jsonEncode(previous) == jsonEncode(source);
  final temporary = File('${sidecar.path}.tmp');
  await temporary.writeAsString(jsonEncode(source), flush: true);
  if (await sidecar.exists()) await sidecar.delete();
  await temporary.rename(sidecar.path);
  return same;
}
