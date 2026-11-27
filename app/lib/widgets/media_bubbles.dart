import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_message.dart';
import '../services/gateway_client.dart';
import '../services/sticker_intent.dart';

/// Reads pixel dimensions from PNG/GIF/WebP/JPEG header bytes without full decode.
Size? probeImageDimensions(Uint8List bytes) {
  if (bytes.length < 10) return null;

  if (bytes.length >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    final w = (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
    final h = (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
    if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
  }

  if (bytes.length >= 10 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    final w = bytes[6] | (bytes[7] << 8);
    final h = bytes[8] | (bytes[9] << 8);
    if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
  }

  if (bytes.length >= 30 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    final chunk = String.fromCharCodes(bytes.sublist(12, 16));
    if (chunk == 'VP8X' && bytes.length >= 30) {
      final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
      final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
      if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
    } else if (chunk == 'VP8L' && bytes.length >= 25 && bytes[20] == 0x2F) {
      final b0 = bytes[21];
      final b1 = bytes[22];
      final b2 = bytes[23];
      final b3 = bytes[24];
      final w = 1 + (b0 | ((b1 & 0x3F) << 8));
      final h = 1 + (((b1 & 0xC0) >> 6) | (b2 << 2) | ((b3 & 0x0F) << 10));
      if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
    } else if (chunk == 'VP8 ' && bytes.length >= 30) {
      final w = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
      final h = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
      if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
    }
  }

  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var i = 2;
    while (i + 8 < bytes.length) {
      if (bytes[i] != 0xFF) {
        i++;
        continue;
      }
      while (i < bytes.length && bytes[i] == 0xFF) {
        i++;
      }
      if (i >= bytes.length) break;
      final marker = bytes[i];
      i++;
      if (marker == 0xD8 ||
          marker == 0xD9 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (i + 1 >= bytes.length) break;
      final segLen = (bytes[i] << 8) | bytes[i + 1];
      if (segLen < 2) break;
      final isSof = marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof && i + 6 < bytes.length) {
        final h = (bytes[i + 3] << 8) | bytes[i + 4];
        final w = (bytes[i + 5] << 8) | bytes[i + 6];
        if (w > 0 && h > 0) return Size(w.toDouble(), h.toDouble());
        break;
      }
      i += segLen;
    }
  }
  return null;
}

/// Uses QQ-style compact sizing for stickers/memes while keeping large photos legible.
BoxConstraints computeChatImageConstraints({
  required MessageSegment segment,
  bool isCustomSticker = false,
  Size? imageSize,
}) {
  final mime = segment.mimeType.toLowerCase();
  final name = segment.filename.toLowerCase();
  var stickerLike = isCustomSticker ||
      mime == 'image/gif' ||
      mime == 'image/webp' ||
      name.endsWith('.gif') ||
      name.endsWith('.webp') ||
      name.contains('sticker') ||
      name.contains('meme') ||
      name.contains('emoji');

  if (!stickerLike &&
      imageSize != null &&
      imageSize.width > 0 &&
      imageSize.height > 0) {
    final maxDim = math.max(imageSize.width, imageSize.height);
    final ratio = imageSize.width / imageSize.height;
    final nearSquare = ratio >= 0.78 && ratio <= 1.28;
    if (maxDim <= 720 || (nearSquare && maxDim <= 1024)) {
      stickerLike = true;
    }
  }

  if (stickerLike) {
    return const BoxConstraints(maxWidth: 148, maxHeight: 156);
  }
  return const BoxConstraints(maxWidth: 204, maxHeight: 240);
}

class _ResolvedChatImage {
  const _ResolvedChatImage(this.file, this.size, {required this.isAnimated});
  final File file;
  final Size? size;
  final bool isAnimated;
}

class PinnedImageBubble extends StatefulWidget {
  const PinnedImageBubble({
    super.key,
    required this.segment,
    required this.gateway,
  });

  final MessageSegment segment;
  final GatewayClient gateway;

  @override
  State<PinnedImageBubble> createState() => _PinnedImageBubbleState();
}

class _PinnedImageBubbleState extends State<PinnedImageBubble> {
  final Object _heroTag = Object();
  Future<_ResolvedChatImage?>? _imageFuture;

  @override
  void initState() {
    super.initState();
    _imageFuture = _loadResolvedImage();
  }

  @override
  void didUpdateWidget(covariant PinnedImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segment.mediaId != widget.segment.mediaId ||
        oldWidget.segment.url != widget.segment.url) {
      _imageFuture = _loadResolvedImage();
    }
  }

  Future<_ResolvedChatImage?> _loadResolvedImage() async {
    final file = await widget.gateway.getOrFetchMediaFile(widget.segment);
    if (file == null || !await file.exists()) return null;
    Size? dims;
    var animated = false;
    try {
      final raf = await file.open();
      try {
        final header = await raf.read(65536);
        dims = probeImageDimensions(header);
        animated = isAnimatedImageBytes(header);
        if (!animated &&
            header.length == 65536 &&
            header[0] == 0x47 &&
            header[1] == 0x49 &&
            header[2] == 0x46) {
          // Large multi-frame GIF whose 2nd frame begins after the first 64KB
          animated = await isAnimatedImageFile(file);
        }
      } finally {
        await raf.close();
      }
    } catch (_) {}
    return _ResolvedChatImage(file, dims, isAnimated: animated);
  }

  void _openFullScreen(File file) {
    Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black,
        transitionDuration: const Duration(milliseconds: 220),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (ctx, animation, secondaryAnimation) => CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(ctx).pop(),
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Dismissible(
                key: ValueKey('img_${file.path}'),
                direction: DismissDirection.down,
                onDismissed: (_) => Navigator.of(ctx).pop(),
                child: Stack(
                  children: [
                    Center(
                      child: Hero(
                        tag: _heroTag,
                        child: InteractiveViewer(
                          minScale: 0.6,
                          maxScale: 4.5,
                          child: Image.file(file),
                        ),
                      ),
                    ),
                    SafeArea(
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: IconButton.filledTonal(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isCustomSticker = widget.segment.mediaId.isNotEmpty &&
        widget.gateway.customStickers.any((s) => s.mediaId == widget.segment.mediaId);
    return FutureBuilder<_ResolvedChatImage?>(
      future: _imageFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        final resolved = snapshot.data;
        if (resolved == null || !resolved.file.existsSync()) {
          return Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.broken_image_outlined, size: 18),
                SizedBox(width: 6),
                Text('图片加载失败'),
              ],
            ),
          );
        }
        final constraints = computeChatImageConstraints(
          segment: widget.segment,
          isCustomSticker: isCustomSticker,
          imageSize: resolved.size,
        );
        final isAnimatedGif = resolved.isAnimated;
        final stickerTag = widget.segment.effectiveStickerName;
        return GestureDetector(
          onTap: () => _openFullScreen(resolved.file),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: [
                ConstrainedBox(
                  constraints: constraints,
                  child: Hero(
                    tag: _heroTag,
                    child: Image.file(
                      resolved.file,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  ),
                ),
                if (isAnimatedGif)
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: const Text(
                        'GIF',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                if (stickerTag.isNotEmpty)
                  Positioned(
                    right: 5,
                    bottom: 5,
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 110),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.52),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        stickerTag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 10),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class VoiceBubble extends StatefulWidget {
  const VoiceBubble({
    super.key,
    required this.segment,
    required this.gateway,
    required this.isUser,
    this.foregroundColor,
  });

  final MessageSegment segment;
  final GatewayClient gateway;
  final bool isUser;
  final Color? foregroundColor;

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<Duration>? _posSub;

  bool _loading = false;
  bool _playing = false;
  Duration _duration = Duration.zero;
  Duration _position = Duration.zero;

  @override
  void initState() {
    super.initState();
    _stateSub = _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() {
        _playing = state == PlayerState.playing;
        if (state == PlayerState.completed) {
          _position = Duration.zero;
        }
      });
    });
    _durSub = _player.onDurationChanged.listen((d) {
      if (!mounted) return;
      setState(() => _duration = d);
    });
    _posSub = _player.onPositionChanged.listen((p) {
      if (!mounted) return;
      setState(() => _position = p);
    });
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _durSub?.cancel();
    _posSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _togglePlay() async {
    if (_loading) return;
    if (_playing) {
      await _player.pause();
      return;
    }
    setState(() => _loading = true);
    try {
      final file = await widget.gateway.getOrFetchMediaFile(widget.segment);
      if (!mounted) return;
      if (file == null || !file.existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('语音下载失败')),
        );
        return;
      }
      await _player.play(DeviceFileSource(file.path));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('语音播放失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _formatLabel() {
    if (_duration.inSeconds > 0) {
      final secs = _playing && _position.inSeconds > 0 ? _position.inSeconds : _duration.inSeconds;
      return '${secs}s';
    }
    final kb = (widget.segment.sizeBytes / 1024).round();
    return kb > 0 ? '语音 ${kb}KB' : '语音消息';
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.foregroundColor ??
        (widget.isUser ? Colors.white : Theme.of(context).colorScheme.onSurface);
    final progress = (_duration.inMilliseconds > 0)
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return InkWell(
      onTap: _togglePlay,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_loading)
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(
                _playing ? Icons.pause_circle_filled : Icons.play_circle_filled,
                color: fg,
                size: 26,
              ),
            const SizedBox(width: 8),
            SizedBox(
              width: 72,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: _playing || progress > 0 ? progress : 0,
                  minHeight: 4,
                  backgroundColor: fg.withValues(alpha: 0.22),
                  valueColor: AlwaysStoppedAnimation<Color>(fg),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(_formatLabel(), style: TextStyle(color: fg, fontSize: 13)),
          ],
        ),
      ),
    );
  }
}
