import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

/// Formats a smart iOS-style timestamp separator between message clusters.
String formatMessageTimeDivider(int createdAtSeconds, {DateTime? now}) {
  if (createdAtSeconds <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(createdAtSeconds * 1000);
  final ref = now ?? DateTime.now();
  final sameDay = dt.year == ref.year && dt.month == ref.month && dt.day == ref.day;
  if (sameDay) {
    return DateFormat('HH:mm').format(dt);
  }
  final yesterday = ref.subtract(const Duration(days: 1));
  if (dt.year == yesterday.year && dt.month == yesterday.month && dt.day == yesterday.day) {
    return '昨天 ${DateFormat('HH:mm').format(dt)}';
  }
  if (dt.year == ref.year) {
    return DateFormat('M月d日 HH:mm').format(dt);
  }
  return DateFormat('yyyy年M月d日 HH:mm').format(dt);
}

class MessageTimeDivider extends StatelessWidget {
  const MessageTimeDivider({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    if (label.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }
}

class MessageBubble extends StatefulWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.gateway,
    this.quotedMessage,
    this.highlighted = false,
    this.showHeader = true,
    this.showAvatar = true,
    this.compactTop = false,
    this.onQuoteTap,
    this.onLongPress,
    this.onRetry,
    this.onAvatarDoubleTap,
    this.onSwipeReply,
    this.reactions = const [],
    this.onReactionTap,
  });

  final ChatMessage message;
  final GatewayClient gateway;
  final ChatMessage? quotedMessage;
  final bool highlighted;
  final bool showHeader;
  final bool showAvatar;
  final bool compactTop;
  final VoidCallback? onQuoteTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onRetry;
  final VoidCallback? onAvatarDoubleTap;
  final VoidCallback? onSwipeReply;
  final List<String> reactions;
  final ValueChanged<String>? onReactionTap;

  @override
  State<MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<MessageBubble> {
  double _dragOffset = 0;
  bool _triggeredSwipeHaptic = false;

  static const double _swipeThreshold = 46;
  static const double _maxDrag = 64;

  void _handleDragUpdate(DragUpdateDetails details) {
    if (widget.onSwipeReply == null || widget.message.onebotMsgId <= 0) return;
    final isUser = widget.message.isUser;
    final delta = details.delta.dx;
    // Allow swiping inward: right for bot messages, left for user messages
    final next = (_dragOffset + delta).clamp(isUser ? -_maxDrag : 0.0, isUser ? 0.0 : _maxDrag);
    if ((next.abs() >= _swipeThreshold) && !_triggeredSwipeHaptic) {
      _triggeredSwipeHaptic = true;
      HapticFeedback.selectionClick();
    } else if (next.abs() < _swipeThreshold && _triggeredSwipeHaptic) {
      _triggeredSwipeHaptic = false;
    }
    if (next != _dragOffset) {
      setState(() => _dragOffset = next);
    }
  }

  void _handleDragEnd(DragEndDetails details) {
    final shouldReply = _dragOffset.abs() >= _swipeThreshold;
    setState(() {
      _dragOffset = 0;
      _triggeredSwipeHaptic = false;
    });
    if (shouldReply) {
      widget.onSwipeReply?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    if (message.isSystem) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            message.plainText,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.65),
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
    final hasUserAvatar = widget.gateway.userAvatarBytes != null;
    final swipeProgress = (_dragOffset.abs() / _swipeThreshold).clamp(0.0, 1.0);

    final rowContent = AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      color: widget.highlighted ? palette.accent.withValues(alpha: 0.16) : Colors.transparent,
      padding: EdgeInsets.fromLTRB(12, widget.compactTop ? 2 : 6, 12, 4),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_dragOffset.abs() > 4)
            Positioned(
              left: isUser ? null : 8,
              right: isUser ? 8 : null,
              child: Opacity(
                opacity: swipeProgress,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: palette.accent.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.reply_rounded, size: 17, color: palette.accent),
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dragOffset, 0),
            child: Row(
              mainAxisAlignment: isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isUser) ...[
                  if (widget.showAvatar)
                    GestureDetector(
                      onDoubleTap: widget.onAvatarDoubleTap,
                      child: YelingAvatar(
                        avatarBytes: widget.gateway.botAvatarBytes,
                        fallbackText: message.senderName,
                        radius: 18,
                      ),
                    )
                  else
                    const SizedBox(width: 36),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Column(
                    crossAxisAlignment: isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                    children: [
                      if (widget.showHeader && timeText.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3, left: 4, right: 4),
                          child: Text(
                            isUser ? timeText : '${message.senderName} · $timeText',
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurface.withValues(alpha: 0.48),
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
                              onPressed: widget.onRetry,
                              icon: const Icon(Icons.error_outline, color: Colors.redAccent, size: 20),
                              tooltip: '重新发送',
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            ),
                          Flexible(
                            child: GestureDetector(
                              onLongPress: widget.onLongPress,
                              onSecondaryTap: widget.onLongPress,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: math.min(MediaQuery.sizeOf(context).width * 0.74, 540),
                                ),
                                child: Container(
                                  padding: standaloneImage
                                      ? EdgeInsets.zero
                                      : const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                                  decoration: standaloneImage
                                      ? null
                                      : BoxDecoration(
                                          color: bubbleColor,
                                          borderRadius: BorderRadius.only(
                                            topLeft: Radius.circular(!isUser && widget.compactTop ? 8 : 18),
                                            topRight: Radius.circular(isUser && widget.compactTop ? 8 : 18),
                                            bottomLeft: Radius.circular(isUser ? 18 : 5),
                                            bottomRight: Radius.circular(isUser ? 5 : 18),
                                          ),
                                          border: (!isUser && !isDark)
                                              ? Border.all(color: palette.border, width: 0.7)
                                              : null,
                                          boxShadow: !isDark
                                              ? [
                                                  BoxShadow(
                                                    color: Colors.black.withValues(alpha: 0.04),
                                                    blurRadius: 6,
                                                    offset: const Offset(0, 2),
                                                  ),
                                                ]
                                              : null,
                                        ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (message.replyToMsgId != null)
                                        GestureDetector(
                                          onTap: widget.onQuoteTap,
                                          child: Container(
                                            margin: const EdgeInsets.only(bottom: 6),
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                            decoration: BoxDecoration(
                                              color: isUser
                                                  ? Colors.black.withValues(alpha: 0.16)
                                                  : (isDark
                                                      ? Colors.white.withValues(alpha: 0.07)
                                                      : Colors.black.withValues(alpha: 0.05)),
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border(
                                                left: BorderSide(color: palette.secondary, width: 3),
                                              ),
                                            ),
                                            child: Text(
                                              widget.quotedMessage != null
                                                  ? '回复 ${widget.quotedMessage!.senderName}: ${widget.quotedMessage!.quotePreview}'
                                                  : '回复消息 #${message.replyToMsgId}',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: textColor.withValues(alpha: 0.82),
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
                      if (widget.reactions.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            alignment: isUser ? WrapAlignment.end : WrapAlignment.start,
                            children: [
                              for (final emoji in widget.reactions)
                                GestureDetector(
                                  onTap: widget.onReactionTap == null
                                      ? null
                                      : () => widget.onReactionTap!(emoji),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.10)
                                          : palette.accent.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: palette.accent.withValues(alpha: 0.25),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Text(emoji, style: const TextStyle(fontSize: 13)),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (isUser) ...[
                  if (hasUserAvatar) ...[
                    const SizedBox(width: 8),
                    if (widget.showAvatar)
                      YelingAvatar(
                        avatarBytes: widget.gateway.userAvatarBytes,
                        fallbackText: message.senderName,
                        radius: 16,
                      )
                    else
                      const SizedBox(width: 32),
                  ] else
                    const SizedBox(width: 4),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (widget.onSwipeReply == null || message.onebotMsgId <= 0) {
      return rowContent;
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _handleDragUpdate,
      onHorizontalDragEnd: _handleDragEnd,
      onHorizontalDragCancel: () => setState(() {
        _dragOffset = 0;
        _triggeredSwipeHaptic = false;
      }),
      child: rowContent,
    );
  }

  List<Widget> _buildSegments(
    BuildContext context,
    Color textColor, {
    bool standaloneImage = false,
  }) {
    final widgets = <Widget>[];
    for (final seg in widget.message.segments) {
      if (seg.type == 'reply') continue;
      if (seg.type == 'text' && seg.text.trim().isNotEmpty) {
        widgets.add(
          SelectableText(
            seg.text,
            style: TextStyle(color: textColor, fontSize: 15.5, height: 1.42),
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
            child: PinnedImageBubble(segment: seg, gateway: widget.gateway),
          ),
        );
      } else if (seg.type == 'record') {
        widgets.add(
          VoiceBubble(
            segment: seg,
            gateway: widget.gateway,
            isUser: widget.message.isUser,
            foregroundColor: textColor,
          ),
        );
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
    if (widgets.isEmpty && widget.message.plainText.isNotEmpty) {
      widgets.add(
        SelectableText(
          widget.message.plainText,
          style: TextStyle(color: textColor, fontSize: 15.5, height: 1.42),
        ),
      );
    }
    return widgets;
  }
}
