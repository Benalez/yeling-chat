import 'dart:convert';

import '../services/sticker_intent.dart';

class CustomSticker {
  const CustomSticker({
    required this.id,
    this.mediaId = '',
    this.label = '',
    this.localPath = '',
    this.filename = '',
    this.mimeType = '',
    this.url = '',
    this.createdAt = 0,
  });

  final String id;
  final String mediaId;
  final String label;
  final String localPath;
  final String filename;
  final String mimeType;
  final String url;
  final int createdAt;

  /// Human-readable semantic name used by AstrBot to understand user intent first.
  String get semanticName =>
      extractMeaningfulStickerName(label: label, filename: filename);

  bool get hasMeaningfulName => semanticName.isNotEmpty;

  bool get isGif =>
      mimeType.toLowerCase().contains('gif') ||
      filename.toLowerCase().endsWith('.gif') ||
      localPath.toLowerCase().endsWith('.gif');

  bool get isAnimated =>
      isGif ||
      mimeType.toLowerCase().contains('webp') ||
      filename.toLowerCase().endsWith('.webp') ||
      localPath.toLowerCase().endsWith('.webp');

  String get displayLabel {
    if (label.trim().isNotEmpty) return label.trim();
    final inferred = semanticName;
    if (inferred.isNotEmpty) return inferred;
    if (filename.trim().isNotEmpty) return filename.trim();
    return isGif ? 'GIF 表情' : '表情包';
  }

  CustomSticker copyWith({
    String? id,
    String? mediaId,
    String? label,
    String? localPath,
    String? filename,
    String? mimeType,
    String? url,
    int? createdAt,
  }) {
    return CustomSticker(
      id: id ?? this.id,
      mediaId: mediaId ?? this.mediaId,
      label: label ?? this.label,
      localPath: localPath ?? this.localPath,
      filename: filename ?? this.filename,
      mimeType: mimeType ?? this.mimeType,
      url: url ?? this.url,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'media_id': mediaId,
        'label': label,
        'local_path': localPath,
        'filename': filename,
        'mime_type': mimeType,
        'url': url,
        'created_at': createdAt,
      };

  factory CustomSticker.fromJson(Map<String, dynamic> json) {
    final mediaId = (json['media_id'] ?? '').toString().trim();
    final rawId = (json['id'] ?? '').toString().trim();
    return CustomSticker(
      id: rawId.isNotEmpty ? rawId : mediaId,
      mediaId: mediaId,
      label: (json['label'] ?? '').toString(),
      localPath: (json['local_path'] ?? '').toString(),
      filename: (json['filename'] ?? '').toString(),
      mimeType: (json['mime_type'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    );
  }

  static List<CustomSticker> decodeList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(CustomSticker.fromJson)
          .where((e) => e.id.isNotEmpty || e.mediaId.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<CustomSticker> items) =>
      jsonEncode(items.map((e) => e.toJson()).toList());
}
