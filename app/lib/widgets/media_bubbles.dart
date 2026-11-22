import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_message.dart';
import '../services/gateway_client.dart';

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
  Future<File?>? _fileFuture;

  @override
  void initState() {
    super.initState();
    _fileFuture = widget.gateway.getOrFetchMediaFile(widget.segment);
  }

  @override
  void didUpdateWidget(covariant PinnedImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.segment.mediaId != widget.segment.mediaId ||
        oldWidget.segment.url != widget.segment.url) {
      _fileFuture = widget.gateway.getOrFetchMediaFile(widget.segment);
    }
  }

  void _openFullScreen(File file) {
    showDialog<void>(
      context: context,
      builder: (ctx) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(ctx).pop(),
        },
        child: Focus(
          autofocus: true,
          child: Dialog.fullscreen(
            backgroundColor: Colors.black,
            child: Stack(
              children: [
                Center(
                  child: InteractiveViewer(
                    minScale: 0.6,
                    maxScale: 4.0,
                    child: Image.file(file),
                  ),
                ),
                Positioned(
                  top: 24,
                  right: 16,
                  child: IconButton.filledTonal(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: _fileFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            width: 160,
            height: 120,
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        }
        final file = snapshot.data;
        if (file == null || !file.existsSync()) {
          return Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black26,
              borderRadius: BorderRadius.circular(10),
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
        return GestureDetector(
          onTap: () => _openFullScreen(file),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220, maxHeight: 260),
              child: Image.file(file, fit: BoxFit.cover),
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
  });

  final MessageSegment segment;
  final GatewayClient gateway;
  final bool isUser;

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
    final fg = widget.isUser ? Colors.white : Theme.of(context).colorScheme.onSurface;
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
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              )
            else
              Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_filled, color: fg, size: 24),
            const SizedBox(width: 8),
            Icon(Icons.graphic_eq, size: 18, color: fg.withOpacity(0.8)),
            const SizedBox(width: 6),
            Text(_formatLabel(), style: TextStyle(color: fg, fontSize: 13.5)),
          ],
        ),
      ),
    );
  }
}
