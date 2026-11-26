import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/custom_sticker.dart';
import '../services/gateway_client.dart';
import '../services/sticker_intent.dart';
import '../theme/yeling_theme.dart';

/// Prompts the user to optionally name a sticker so AstrBot reads its text name first for intent recognition.
Future<String?> promptStickerNameDialog(
  BuildContext context, {
  String initialName = '',
  String title = '设置表情名称（用于 AI 意图识别）',
}) async {
  final ctrl = TextEditingController(text: initialName);
  try {
    return await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: '表情含义 / 名称（如：委屈哭哭、抱抱、无语）',
                hintText: '留空则按原图识别',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
            const SizedBox(height: 4),
            Text(
              '发送带有文字名称的表情包时，AI 会优先读取该名称来精准理解你的情绪意图（GIF 动图同样适用）。',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.65),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('跳过 / 取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  } finally {
    ctrl.dispose();
  }
}

/// Supports importing animated GIF / WebP / PNG / JPG stickers without Android/iOS gallery transcoding.
Future<int> pickAndAddCustomStickers(
  BuildContext context,
  GatewayClient client, {
  bool gifFileMode = false,
}) async {
  bool useFileMode = gifFileMode;
  if (!gifFileMode) {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '导入自定义表情包（支持动图 GIF）',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.gif_box_outlined),
              title: const Text('导入 GIF 动图 / WebP / 表情文件（推荐）'),
              subtitle: const Text('完整保留 GIF 动画帧与原始文件名，不被相册压缩为静图'),
              onTap: () => Navigator.pop(ctx, 'file'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从系统相册快速多选'),
              subtitle: const Text('支持批量导入 PNG / JPG / GIF 图片'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return 0;
    useFileMode = choice == 'file';
  }

  try {
    final res = await FilePicker.platform.pickFiles(
      type: useFileMode ? FileType.custom : FileType.image,
      allowedExtensions: useFileMode ? const ['gif', 'webp', 'png', 'jpg', 'jpeg'] : null,
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty || !context.mounted) return 0;

    final validFiles = <({File file, String originalName})>[];
    for (final picked in res.files) {
      final path = picked.path;
      if (path == null || path.isEmpty) continue;
      validFiles.add((file: File(path), originalName: picked.name.isNotEmpty ? picked.name : p.basename(path)));
    }
    if (validFiles.isEmpty) return 0;

    String? singleLabel;
    if (validFiles.length == 1 && context.mounted) {
      final guessed = extractMeaningfulStickerName(filename: validFiles.first.originalName);
      final entered = await promptStickerNameDialog(
        context,
        initialName: guessed,
        title: '为新表情设置名称（可选）',
      );
      singleLabel = entered ?? guessed;
    }

    var added = 0;
    var gifCount = 0;
    for (final entry in validFiles) {
      final label = validFiles.length == 1
          ? (singleLabel ?? '')
          : extractMeaningfulStickerName(filename: entry.originalName);
      final saved = await client.addCustomStickerFromFile(
        entry.file,
        label: label,
        originalFilename: entry.originalName,
      );
      if (saved != null) {
        added++;
        if (await isAnimatedImageFile(entry.file)) gifCount++;
      }
    }
    if (context.mounted && added > 0) {
      final gifHint = gifCount > 0 ? '（含 $gifCount 个 GIF 动图）' : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已添加 $added 个表情包$gifHint')),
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

  Future<void> _renameSticker(CustomSticker sticker) async {
    final next = await promptStickerNameDialog(
      context,
      initialName: sticker.semanticName.isNotEmpty ? sticker.semanticName : sticker.label,
      title: '编辑表情名称',
    );
    if (next == null || !mounted) return;
    await widget.client.renameCustomSticker(sticker, next);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          next.isEmpty
              ? '已清除表情名称（发送时将由视觉识别）'
              : '已设为「$next」（发送时 AI 将优先读取该名称识别意图）',
        ),
      ),
    );
  }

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

  Future<void> _openStickerActions(CustomSticker sticker) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(sticker.isGif ? Icons.gif_box_outlined : Icons.emoji_emotions_outlined),
              title: Text(sticker.displayLabel, style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(
                sticker.hasMeaningfulName
                    ? 'AI 意图名称：「${sticker.semanticName}」（优先按名称识别）'
                    : '尚未命名（发送时按原图识别，建议命名以提升准确率）',
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.send_outlined),
              title: const Text('立即发送'),
              onTap: () => Navigator.pop(ctx, 'send'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('编辑表情名称（AI 意图识别）'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
              title: const Text('从表情包移除', style: TextStyle(color: Colors.redAccent)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'send') {
      await widget.onSelectSticker(sticker);
    } else if (action == 'rename') {
      await _renameSticker(sticker);
    } else if (action == 'delete') {
      await _confirmDelete(sticker);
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
                    label: const Text('导入/GIF', style: TextStyle(fontSize: 12)),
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
                              '还没有自定义表情包\n点右上角「导入/GIF」添加动图或静图，长按表情可命名（AI 会优先读取名称识别意图）',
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
                              _openStickerActions(sticker);
                            } else {
                              widget.onSelectSticker(sticker);
                            }
                          },
                          onLongPress: () => _openStickerActions(sticker),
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
    required this.onLongPress,
  });

  final GatewayClient client;
  final CustomSticker sticker;
  final YelingPaletteExtension palette;
  final bool manageMode;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_StickerCell> createState() => _StickerCellState();
}

class _ResolvedStickerPreview {
  const _ResolvedStickerPreview(this.file, {required this.isAnimated});
  final File file;
  final bool isAnimated;
}

class _StickerCellState extends State<_StickerCell> {
  late Future<_ResolvedStickerPreview?> _previewFuture;

  @override
  void initState() {
    super.initState();
    _previewFuture = _loadPreview();
  }

  @override
  void didUpdateWidget(covariant _StickerCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sticker.id != widget.sticker.id ||
        oldWidget.sticker.localPath != widget.sticker.localPath ||
        oldWidget.sticker.mediaId != widget.sticker.mediaId) {
      _previewFuture = _loadPreview();
    }
  }

  Future<_ResolvedStickerPreview?> _loadPreview() async {
    final file = await widget.client.ensureStickerFile(widget.sticker);
    if (file == null) return null;
    final animated = await isAnimatedImageFile(file);
    return _ResolvedStickerPreview(file, isAnimated: animated);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final semantic = widget.sticker.semanticName;
    return Material(
      color: dark ? const Color(0xFF1F2433) : const Color(0xFFF3F4F8),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onSecondaryTap: widget.onLongPress,
        child: FutureBuilder<_ResolvedStickerPreview?>(
          future: _previewFuture,
          builder: (context, snap) {
            final preview = snap.data;
            final file = preview?.file;
            final showGifBadge = preview?.isAnimated == true;
            return Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(4, 4, 4, semantic.isNotEmpty ? 16 : 4),
                    child: file == null
                        ? Center(
                            child: Icon(
                              Icons.image_outlined,
                              size: 22,
                              color: dark ? Colors.white38 : Colors.black26,
                            ),
                          )
                        : Image.file(
                            file,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => Icon(
                              Icons.broken_image_outlined,
                              size: 20,
                              color: dark ? Colors.white38 : Colors.black26,
                            ),
                          ),
                  ),
                ),
                if (showGifBadge)
                  Positioned(
                    top: 3,
                    left: 3,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text(
                        'GIF',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                  ),
                if (semantic.isNotEmpty)
                  Positioned(
                    left: 2,
                    right: 2,
                    bottom: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                      decoration: BoxDecoration(
                        color: (dark ? Colors.black : Colors.white).withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        semantic,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 9.5,
                          color: dark ? Colors.white70 : Colors.black87,
                        ),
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
                      child: const Icon(Icons.more_horiz, size: 12, color: Colors.white),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
