import 'dart:io';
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

/// Returns true ONLY when the image bytes actually contain an animated multi-frame image:
/// - GIF87a/GIF89a with >= 2 image descriptor frames (distinguishes animated GIFs from static 1-frame GIFs!)
/// - Animated WebP (VP8X animation flag bit set)
/// - Animated PNG / APNG (`acTL` chunk with num_frames > 1)
bool isAnimatedImageBytes(Uint8List bytes) {
  if (bytes.length < 12) return false;

  // 1. GIF87a / GIF89a — count Image Descriptor blocks (0x2C), short-circuit at 2 frames.
  if (bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    var i = 13;
    if (i >= bytes.length) return false;
    final packed = bytes[10];
    if ((packed & 0x80) != 0) {
      final gctSize = 3 * (1 << ((packed & 0x07) + 1));
      i += gctSize;
    }
    var frames = 0;
    while (i < bytes.length) {
      final blk = bytes[i];
      if (blk == 0x3B) {
        // GIF Trailer
        break;
      } else if (blk == 0x2C) {
        // Image Descriptor
        frames++;
        if (frames >= 2) return true;
        if (i + 10 >= bytes.length) break;
        final lPacked = bytes[i + 9];
        i += 10;
        if ((lPacked & 0x80) != 0) {
          i += 3 * (1 << ((lPacked & 0x07) + 1));
        }
        if (i >= bytes.length) break;
        i += 1; // LZW minimum code size
        while (i < bytes.length && bytes[i] != 0) {
          i += bytes[i] + 1;
        }
        i += 1; // block terminator
      } else if (blk == 0x21) {
        // Extension block
        i += 2;
        while (i < bytes.length && bytes[i] != 0) {
          i += bytes[i] + 1;
        }
        i += 1;
      } else {
        break;
      }
    }
    return false;
  }

  // 2. WebP — VP8X extended header bit 1 (0x02) indicates Animation
  if (bytes.length >= 21 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50 &&
      bytes[12] == 0x56 &&
      bytes[13] == 0x50 &&
      bytes[14] == 0x38 &&
      bytes[15] == 0x58) {
    return (bytes[20] & 0x02) != 0;
  }

  // 3. APNG — scan PNG chunks before IDAT for `acTL` with num_frames > 1
  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    var i = 8;
    while (i + 12 <= bytes.length) {
      final chunkLen = (bytes[i] << 24) |
          (bytes[i + 1] << 16) |
          (bytes[i + 2] << 8) |
          bytes[i + 3];
      if (chunkLen < 0) break;
      final t0 = bytes[i + 4];
      final t1 = bytes[i + 5];
      final t2 = bytes[i + 6];
      final t3 = bytes[i + 7];
      // 'acTL'
      if (t0 == 0x61 && t1 == 0x63 && t2 == 0x54 && t3 == 0x4C && chunkLen >= 8 && i + 12 <= bytes.length) {
        final numFrames = (bytes[i + 8] << 24) |
            (bytes[i + 9] << 16) |
            (bytes[i + 10] << 8) |
            bytes[i + 11];
        return numFrames > 1;
      }
      // 'IDAT' — acTL must appear before IDAT per APNG spec
      if (t0 == 0x49 && t1 == 0x44 && t2 == 0x41 && t3 == 0x54) {
        return false;
      }
      i += 12 + chunkLen;
    }
  }

  return false;
}

/// Inspects an image file on disk and returns true only if it is truly multi-frame animated.
Future<bool> isAnimatedImageFile(File file) async {
  try {
    if (!await file.exists()) return false;
    final raf = await file.open();
    try {
      final head = await raf.read(32);
      if (head.length < 12) return false;
      // Fast-path: JPEG / BMP are never animated
      if (head[0] == 0xFF && head[1] == 0xD8) return false;
      if (head[0] == 0x42 && head[1] == 0x4D) return false;
      // WebP VP8X animation flag lives in the first 21 bytes
      if (head[0] == 0x52 && head[1] == 0x49 && head[8] == 0x57 && head[9] == 0x45) {
        return isAnimatedImageBytes(head);
      }
    } finally {
      await raf.close();
    }
    final bytes = await file.readAsBytes();
    return isAnimatedImageBytes(bytes);
  } catch (_) {
    return false;
  }
}
