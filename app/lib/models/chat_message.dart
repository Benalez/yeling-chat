import 'dart:convert';

import '../services/sticker_intent.dart';

enum MessageSendStatus { sent, sending, failed }

class MessageSegment {
  const MessageSegment({
    required this.type,
    this.text = '',
    this.mediaId = '',
    this.url = '',
    this.filename = '',
    this.mimeType = '',
    this.sizeBytes = 0,
    this.faceId = '',
    this.faceName = '',
    this.replyId,
    this.isSticker = false,
    this.stickerName = '',
  });

  final String type;
  final String text;
  final String mediaId;
  final String url;
  final String filename;
  final String mimeType;
  final int sizeBytes;
  final String faceId;
  final String faceName;
  final int? replyId;
  final bool isSticker;
  final String stickerName;

  bool get isGif =>
      mimeType.toLowerCase().contains('gif') || filename.toLowerCase().endsWith('.gif');

  String get effectiveStickerName => extractMeaningfulStickerName(
        label: stickerName,
        filename: isSticker ? filename : '',
      );

  factory MessageSegment.fromJson(Map<String, dynamic> json) {
    final rawType = (json['type'] ?? 'text').toString().toLowerCase();
    final rawReply = json['id'] ?? json['message_id'];
    final rawStickerName = (json['sticker_name'] ?? json['summary'] ?? '').toString().trim();
    final cleanedStickerName = rawStickerName.replaceAll(RegExp(r'^\[+|\]+$'), '').trim();
    return MessageSegment(
      type: rawType,
      text: (json['text'] ?? '').toString(),
      mediaId: (json['media_id'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      filename: (json['filename'] ?? '').toString(),
      mimeType: (json['mime_type'] ?? '').toString(),
      sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
      faceId: (json['id'] ?? '').toString(),
      faceName: (json['name'] ?? '').toString(),
      replyId: rawReply is num ? rawReply.toInt() : int.tryParse('${rawReply ?? ''}'),
      isSticker: json['is_sticker'] == true || cleanedStickerName.isNotEmpty,
      stickerName: cleanedStickerName,
    );
  }

  Map<String, dynamic> toJson() {
    switch (type) {
      case 'text':
        return {'type': 'text', 'text': text};
      case 'reply':
        return {'type': 'reply', 'id': replyId};
      case 'face':
        return {'type': 'face', 'id': faceId, if (faceName.isNotEmpty) 'name': faceName};
      case 'image':
      case 'record':
      case 'file':
      case 'video':
        return {
          'type': type,
          if (mediaId.isNotEmpty) 'media_id': mediaId,
          if (url.isNotEmpty) 'url': url,
          if (filename.isNotEmpty) 'filename': filename,
          if (mimeType.isNotEmpty) 'mime_type': mimeType,
          if (sizeBytes > 0) 'size_bytes': sizeBytes,
          if (isSticker) 'is_sticker': true,
          if (stickerName.trim().isNotEmpty) 'sticker_name': stickerName.trim(),
          if (stickerName.trim().isNotEmpty) 'summary': '[${stickerName.trim()}]',
        };
      default:
        return {'type': type, if (text.isNotEmpty) 'text': text};
    }
  }
}

class ChatMessage {
  const ChatMessage({
    required this.seqId,
    required this.onebotMsgId,
    required this.direction,
    required this.senderUin,
    required this.receiverUin,
    required this.senderName,
    required this.segments,
    required this.plainText,
    required this.createdAt,
    this.replyToMsgId,
    this.clientMsgId,
    this.sendStatus = MessageSendStatus.sent,
  });

  final int seqId;
  final int onebotMsgId;
  final String direction; // "user" | "bot" | "system"
  final String senderUin;
  final String receiverUin;
  final String senderName;
  final List<MessageSegment> segments;
  final String plainText;
  final int? replyToMsgId;
  final String? clientMsgId;
  final int createdAt;
  final MessageSendStatus sendStatus;

  bool get isUser => direction == 'user';
  bool get isSystem => direction == 'system';

  String get stableKey =>
      onebotMsgId > 0 ? 'ob_$onebotMsgId' : (clientMsgId ?? 'ts_${createdAt}_${seqId}_$direction');

  String get quotePreview {
    if (plainText.trim().isNotEmpty) return plainText.trim();
    for (final seg in segments) {
      if (seg.type == 'image') {
        final sName = seg.effectiveStickerName;
        if (sName.isNotEmpty) return '[表情: $sName]';
        return seg.isGif ? '[GIF 表情]' : '[图片]';
      }
      if (seg.type == 'record') return '[语音]';
      if (seg.type == 'file') return '[文件: ${seg.filename}]';
      if (seg.type == 'video') return '[视频]';
      if (seg.type == 'face') return '[${seg.faceName.isNotEmpty ? seg.faceName : "表情"}]';
    }
    return '[消息]';
  }

  ChatMessage copyWith({
    int? seqId,
    int? onebotMsgId,
    MessageSendStatus? sendStatus,
    List<MessageSegment>? segments,
  }) {
    return ChatMessage(
      seqId: seqId ?? this.seqId,
      onebotMsgId: onebotMsgId ?? this.onebotMsgId,
      direction: direction,
      senderUin: senderUin,
      receiverUin: receiverUin,
      senderName: senderName,
      segments: segments ?? this.segments,
      plainText: plainText,
      replyToMsgId: replyToMsgId,
      clientMsgId: clientMsgId,
      createdAt: createdAt,
      sendStatus: sendStatus ?? this.sendStatus,
    );
  }

  factory ChatMessage.fromGatewayJson(Map<String, dynamic> json) {
    final rawSegs = json['segments'] as List<dynamic>? ?? const [];
    final segs = rawSegs
        .whereType<Map<String, dynamic>>()
        .map(MessageSegment.fromJson)
        .toList();
    return ChatMessage(
      seqId: (json['seq_id'] as num?)?.toInt() ?? 0,
      onebotMsgId: (json['onebot_msg_id'] as num?)?.toInt() ?? 0,
      direction: (json['direction'] ?? 'bot').toString(),
      senderUin: (json['sender_uin'] ?? '').toString(),
      receiverUin: (json['receiver_uin'] ?? '').toString(),
      senderName: (json['sender_name'] ?? '').toString(),
      segments: segs,
      plainText: (json['plain_text'] ?? '').toString(),
      replyToMsgId: (json['reply_to_msg_id'] as num?)?.toInt(),
      clientMsgId: json['client_msg_id']?.toString(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toDbRow(String profileId) => {
        'profile_id': profileId,
        'seq_id': seqId,
        'onebot_msg_id': onebotMsgId,
        'direction': direction,
        'sender_uin': senderUin,
        'receiver_uin': receiverUin,
        'sender_name': senderName,
        'segments_json': jsonEncode(segments.map((e) => e.toJson()).toList()),
        'plain_text': plainText,
        'reply_to_msg_id': replyToMsgId,
        'client_msg_id': clientMsgId,
        'created_at': createdAt,
        'send_status': sendStatus.name,
      };

  factory ChatMessage.fromDbRow(Map<String, dynamic> row) {
    final decodedSegs = jsonDecode((row['segments_json'] ?? '[]').toString()) as List<dynamic>;
    final statusName = (row['send_status'] ?? 'sent').toString();
    final status = MessageSendStatus.values.firstWhere(
      (e) => e.name == statusName,
      orElse: () => MessageSendStatus.sent,
    );
    return ChatMessage(
      seqId: (row['seq_id'] as num?)?.toInt() ?? 0,
      onebotMsgId: (row['onebot_msg_id'] as num?)?.toInt() ?? 0,
      direction: (row['direction'] ?? 'bot').toString(),
      senderUin: (row['sender_uin'] ?? '').toString(),
      receiverUin: (row['receiver_uin'] ?? '').toString(),
      senderName: (row['sender_name'] ?? '').toString(),
      segments: decodedSegs.whereType<Map<String, dynamic>>().map(MessageSegment.fromJson).toList(),
      plainText: (row['plain_text'] ?? '').toString(),
      replyToMsgId: (row['reply_to_msg_id'] as num?)?.toInt(),
      clientMsgId: row['client_msg_id']?.toString(),
      createdAt: (row['created_at'] as num?)?.toInt() ?? 0,
      sendStatus: status,
    );
  }
}
