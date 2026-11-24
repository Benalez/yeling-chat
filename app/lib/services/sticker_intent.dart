import 'dart:typed_data';

import 'package:path/path.dart' as p;

final RegExp _genericStickerStemRe = RegExp(
  r'^(?:img|dsc|pxl|screenshot|image_picker|scaled|mmexport|wx_camera|qq图片|wechatimg|file|photo|image|sticker|media|tmp|temp|cache)[_\-\s0-9]*$',
  caseSensitive: false,
);
final RegExp _pureDigitsRe = RegExp(r'^\d{5,}$');
final RegExp _hexHashRe = RegExp(r'^[0-9a-f]{12,}$', caseSensitive: false);
final RegExp _uuidRe = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);
final RegExp _dateStampRe = RegExp(
  r'^\d{4}[-_]?\d{2}[-_]?\d{2}[_\-\sT]?\d{2}[-_:]?\d{2}',
);
final RegExp _imageExtRe = RegExp(
  r'\.(?:gif|webp|png|jpe?g|bmp|heic|avif)$',
  caseSensitive: false,
);

/// Extracts a meaningful human-readable sticker name (e.g. "委屈哭哭", "抱抱", "doge")
/// while filtering out auto-generated camera/timestamp/hash filenames.
String extractMeaningfulStickerName({
  String label = '',
  String filename = '',
}) {
  for (final raw in [label.trim(), filename.trim()]) {
    if (raw.isEmpty) continue;
    final cleanBrackets = raw.replaceAll(RegExp(r'^\[+|\]+$'), '').trim();
    if (cleanBrackets.isEmpty) continue;
    final base = p.basename(cleanBrackets);
    final stem = base.replaceAll(_imageExtRe, '').trim();
    if (stem.isEmpty || stem.length > 32) continue;
    if (_pureDigitsRe.hasMatch(stem)) continue;
    if (_hexHashRe.hasMatch(stem)) continue;
    if (_uuidRe.hasMatch(stem)) continue;
    if (_dateStampRe.hasMatch(stem)) continue;
    if (_genericStickerStemRe.hasMatch(stem)) continue;
    return stem;
  }
  return '';
}

/// Sniffs magic header bytes of an image so Android SAF / cache files without extensions
/// still retain exact `.gif` / `.webp` / `.png` / `.jpg` format and animation support.
({String ext, String mime})? sniffImageFormat(Uint8List bytes) {
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return (ext: '.gif', mime: 'image/gif');
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return (ext: '.webp', mime: 'image/webp');
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return (ext: '.png', mime: 'image/png');
  }
  if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
    return (ext: '.jpg', mime: 'image/jpeg');
  }
  return null;
}
