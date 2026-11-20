const imageExtensions = {
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'tif',
  'tiff',
  'heic',
  'heif',
};
bool isDirectoryRow(Map<String, dynamic> row) =>
    {'folder', 'collection', 'group'}.contains(row['kind']);
bool isMediaRow(Map<String, dynamic> row) =>
    {'video', 'image'}.contains(row['kind']);
String fileMime(String name) {
  final ext = name.split('.').last.toLowerCase();
  return switch (ext) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'tif' || 'tiff' => 'image/tiff',
    'heic' || 'heif' => 'image/heif',
    'png' || 'webp' || 'gif' || 'bmp' => 'image/$ext',
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'mkv' => 'video/x-matroska',
    'webm' => 'video/webm',
    _ => 'application/octet-stream',
  };
}
