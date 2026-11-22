import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/chat_message.dart';
import '../services/face_catalog.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';
import 'media_bubbles.dart';
import 'yeling_avatar.dart';

/// Returns true when a message consists purely of image(s)/sticker(s) without
/// text, voice, file, or quote header, matching QQ's borderless sticker layout.
bool isStandaloneImageMessage(ChatMessage message) {
  if (message.replyToMsgId != null) return false;
  var hasImage = false;
  for (final seg in message.segments) {
    if (seg.type == 'reply') continue;
    if (seg.type == 'text' && seg.text.trim().isEmpty) continue;
    if (seg.type == 'image') {
      hasImage = true;
      continue;
    }
    return false;
  }
  return hasImage;
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.gateway,
    this.quotedMessage,
    this.highlighted = false,
    this.onQuoteTap,
    this.onLongPress,
    this.onRetry,
    this.onAvatarDoubleTap,
  });

  final ChatMessage message;
  final GatewayClient gateway;
  final ChatMessage? quotedMessage;
  final bool highlighted;
  final VoidCallback? onQuoteTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onRetry;
  final VoidCallback? onAvatarDoubleTap;

  @override
  Widget build(BuildContext context) {
    if (message.isSystem) {
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white10,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            message.plainText,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurface.withOpacity(0.65),
            ),
          ),
        ),
      );
    }

    final isUser = message.isUser;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final palette = YelingPaletteExtension.of(context);
    final bubbleColor = isUser ? palette.userBubble : palette.botBubble;
    final textColor = isUser ? palette.onUserBubble : palette.onBotBubble;
    final standaloneImage = isStandaloneImageMessage(message);
    final timeText = message.createdAt > 0
        ? DateFormat('HH:mm').format(DateTime.fromMillisecondsSinceEpoch(message.createdAt * 1000))
        : '';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 280),
      color: highlighted ? palette.accent.withValues(alpha: 0.18) : Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Row(
        mainAxisAlignment: isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isUser) ...[
            GestureDetector(
              onDoubleTap: onAvatarDoubleTap,
              child: YelingAvatar(
                avatarBytes: gateway.botAvatarBytes,
                fallbackText: message.senderName,
                radius: 18,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment: isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (timeText.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3, left: 4, right: 4),
                    child: Text(
                      isUser ? timeText : '${message.senderName} · $timeText',
                      style: TextStyle(
                        fontSize: 11,
                        color: theme.colorScheme.onSurface.withOpacity(0.5),
                      ),
                    ),
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (isUser && message.sendStatus == MessageSendStatus.sending)
                      const Padding(
                        padding: EdgeInsets.only(right: 6, bottom: 4),
                        child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        ),
                      ),
                    if (isUser && message.sendStatus == MessageSendStatus.failed)
                      IconButton(
                        onPressed: onRetry,
                        icon: const Icon(Icons.error_outline, color: Colors.redAccent, size: 20),
                        tooltip: '重新发送',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                      ),
                    Flexible(
                      child: GestureDetector(
                        onLongPress: onLongPress,
                        onSecondaryTap: onLongPress,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: math.min(MediaQuery.sizeOf(context).width * 0.72, 540),
                          ),
                          child: Container(
                            padding: standaloneImage
                                ? EdgeInsets.zero
                                : const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            decoration: standaloneImage
                                ? null
                                : BoxDecoration(
                                    color: bubbleColor,
                                    borderRadius: BorderRadius.only(
                                      topLeft: const Radius.circular(16),
                                      topRight: const Radius.circular(16),
                                      bottomLeft: Radius.circular(isUser ? 16 : 4),
                                      bottomRight: Radius.circular(isUser ? 4 : 16),
                                    ),
                                    border: (!isUser && !isDark)
                                        ? Border.all(color: palette.border)
                                        : null,
                                  ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (message.replyToMsgId != null)
                                  GestureDetector(
                                    onTap: onQuoteTap,
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 6),
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: Colors.black26,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border(
                                          left: BorderSide(color: palette.secondary, width: 3),
                                        ),
                                      ),
                                      child: Text(
                                        quotedMessage != null
                                            ? '回复 ${quotedMessage!.senderName}: ${quotedMessage!.quotePreview}'
                                            : '回复消息 #${message.replyToMsgId}',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: textColor.withOpacity(0.8),
                                        ),
                                      ),
                                    ),
                                  ),
                                ..._buildSegments(
                                  context,
                                  textColor,
                                  standaloneImage: standaloneImage,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (isUser) const SizedBox(width: 6),
        ],
      ),
    );
  }

  List<Widget> _buildSegments(
    BuildContext context,
    Color textColor, {
    bool standaloneImage = false,
  }) {
    final widgets = <Widget>[];
    for (final seg in message.segments) {
      if (seg.type == 'reply') continue;
      if (seg.type == 'text' && seg.text.trim().isNotEmpty) {
        widgets.add(
          SelectableText(
            seg.text,
            style: TextStyle(color: textColor, fontSize: 15, height: 1.4),
          ),
        );
      } else if (seg.type == 'face') {
        widgets.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 2),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              FaceCatalog.formatBadge(seg.faceId, seg.faceName),
              style: TextStyle(color: textColor, fontSize: 13.5),
            ),
          ),
        );
      } else if (seg.type == 'image') {
        widgets.add(
          Padding(
            padding: EdgeInsets.symmetric(vertical: standaloneImage ? 2 : 3),
            child: PinnedImageBubble(segment: seg, gateway: gateway),
          ),
        );
      } else if (seg.type == 'record') {
        widgets.add(VoiceBubble(segment: seg, gateway: gateway, isUser: message.isUser));
      } else if (seg.type == 'file' || seg.type == 'video') {
        widgets.add(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                seg.type == 'video' ? Icons.videocam_outlined : Icons.insert_drive_file_outlined,
                size: 18,
                color: textColor,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  seg.filename.isNotEmpty ? seg.filename : '[${seg.type}]',
                  style: TextStyle(color: textColor, fontSize: 13.5),
                ),
              ),
            ],
          ),
        );
      }
    }
    if (widgets.isEmpty && message.plainText.isNotEmpty) {
      widgets.add(
        SelectableText(
          message.plainText,
          style: TextStyle(color: textColor, fontSize: 15, height: 1.4),
        ),
      );
    }
    return widgets;
  }
}
