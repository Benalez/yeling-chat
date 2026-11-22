import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/custom_sticker.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';

Future<int> pickAndAddCustomStickers(BuildContext context, GatewayClient client) async {
  try {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty) return 0;

    var added = 0;
    for (final picked in res.files) {
      final path = picked.path;
      if (path == null || path.isEmpty) continue;
      final saved = await client.addCustomStickerFromFile(File(path));
      if (saved != null) added++;
    }
    if (context.mounted && added > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已添加 $added 个表情包')),
      );
    }
    return added;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('添加表情包失败: $e')),
      );
    }
    return 0;
  }
}

class CustomStickerGrid extends StatefulWidget {
  const CustomStickerGrid({
    super.key,
    required this.client,
    required this.onSelectSticker,
    this.padding = const EdgeInsets.all(8),
    this.crossAxisCount = 5,
  });

  final GatewayClient client;
  final Future<void> Function(CustomSticker sticker) onSelectSticker;
  final EdgeInsetsGeometry padding;
  final int crossAxisCount;

  @override
  State<CustomStickerGrid> createState() => _CustomStickerGridState();
}

class _CustomStickerGridState extends State<CustomStickerGrid> {
  bool _manageMode = false;

  Future<void> _confirmDelete(CustomSticker sticker) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除表情包'),
        content: Text('确定从我的表情包中移除「${sticker.displayLabel}」吗？（聊天记录中的原图不会受影响）'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) {
      await widget.client.removeCustomSticker(sticker);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final stickers = widget.client.customStickers;
        final palette = YelingPaletteExtension.of(context);
        final dark = Theme.of(context).brightness == Brightness.dark;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  Text(
                    '我的表情包 (${stickers.length})',
                    style: TextStyle(
                      fontSize: 12,
                      color: dark ? Colors.white60 : Colors.black54,
                    ),
                  ),
                  const Spacer(),
                  if (stickers.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => setState(() => _manageMode = !_manageMode),
                      icon: Icon(_manageMode ? Icons.check : Icons.edit_outlined, size: 15),
                      label: Text(_manageMode ? '完成' : '管理', style: const TextStyle(fontSize: 12)),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      ),
                    ),
                  FilledButton.tonalIcon(
                    onPressed: () => pickAndAddCustomStickers(context, widget.client),
                    icon: const Icon(Icons.add_photo_alternate_outlined, size: 15),
                    label: const Text('添加', style: TextStyle(fontSize: 12)),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: stickers.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '还没有自定义表情包\n可点右上角「添加」选图，或长按/右键聊天图片「存为表情包」',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: dark ? Colors.white54 : Colors.black54,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : GridView.builder(
                      padding: widget.padding,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: widget.crossAxisCount,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                      ),
                      itemCount: stickers.length,
                      itemBuilder: (context, idx) {
                        final sticker = stickers[idx];
                        return _StickerCell(
                          client: widget.client,
                          sticker: sticker,
                          palette: palette,
                          manageMode: _manageMode,
                          onTap: () {
                            if (_manageMode) {
                              _confirmDelete(sticker);
                            } else {
                              widget.onSelectSticker(sticker);
                            }
                          },
                          onDelete: () => _confirmDelete(sticker),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _StickerCell extends StatefulWidget {
  const _StickerCell({
    required this.client,
    required this.sticker,
    required this.palette,
    required this.manageMode,
    required this.onTap,
    required this.onDelete,
  });

  final GatewayClient client;
  final CustomSticker sticker;
  final YelingPaletteExtension palette;
  final bool manageMode;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_StickerCell> createState() => _StickerCellState();
}

class _StickerCellState extends State<_StickerCell> {
  late Future<File?> _fileFuture;

  @override
  void initState() {
    super.initState();
    _fileFuture = widget.client.ensureStickerFile(widget.sticker);
  }

  @override
  void didUpdateWidget(covariant _StickerCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sticker.id != widget.sticker.id ||
        oldWidget.sticker.localPath != widget.sticker.localPath ||
        oldWidget.sticker.mediaId != widget.sticker.mediaId) {
      _fileFuture = widget.client.ensureStickerFile(widget.sticker);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: dark ? const Color(0xFF1F2433) : const Color(0xFFF3F4F8),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: widget.onTap,
        onLongPress: widget.onDelete,
        onSecondaryTap: widget.onDelete,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: FutureBuilder<File?>(
                  future: _fileFuture,
                  builder: (context, snap) {
                    final file = snap.data;
                    if (file == null) {
                      return Center(
                        child: Icon(
                          Icons.image_outlined,
                          size: 22,
                          color: dark ? Colors.white38 : Colors.black26,
                        ),
                      );
                    }
                    return Image.file(
                      file,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.broken_image_outlined,
                        size: 20,
                        color: dark ? Colors.white38 : Colors.black26,
                      ),
                    );
                  },
                ),
              ),
            ),
            if (widget.manageMode)
              Positioned(
                top: 2,
                right: 2,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: widget.palette.accent,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close, size: 12, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
