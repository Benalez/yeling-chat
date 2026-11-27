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
  String category = '',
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
        category: category,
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
  static const String _allKey = '__all__';
  static const String _uncategorizedKey = '__uncategorized__';

  bool _manageMode = false;
  String _selectedCategory = _allKey;

  Future<String?> _promptCategoryNameDialog({
    String initialName = '',
    String title = '新建表情包分类',
  }) async {
    final ctrl = TextEditingController(text: initialName);
    try {
      return await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title, style: const TextStyle(fontSize: 16)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            maxLength: 16,
            decoration: const InputDecoration(
              labelText: '分类名称（如：日常、猫猫、搞怪、深夜）',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('取消')),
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

  Future<void> _createAndSelectCategory() async {
    final created = await _promptCategoryNameDialog(title: '新建表情包分类');
    if (created == null || created.trim().isEmpty || !mounted) return;
    final clean = created.trim();
    await widget.client.addStickerCategory(clean);
    if (!mounted) return;
    setState(() => _selectedCategory = clean);
  }

  Future<void> _openCategoryMenu(String cat) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text('分类「$cat」', style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('重命名分类'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
              title: const Text('删除分类（表情保留到默认）', style: TextStyle(color: Colors.redAccent)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'rename') {
      final next = await _promptCategoryNameDialog(initialName: cat, title: '重命名分类');
      if (next == null || next.trim().isEmpty || !mounted) return;
      final clean = next.trim();
      await widget.client.renameStickerCategory(cat, clean);
      if (mounted && _selectedCategory == cat) {
        setState(() => _selectedCategory = clean);
      }
    } else if (action == 'delete') {
      await widget.client.deleteStickerCategory(cat);
      if (mounted && _selectedCategory == cat) {
        setState(() => _selectedCategory = _allKey);
      }
    }
  }

  Future<void> _pickStickerCategory(CustomSticker sticker) async {
    final cats = widget.client.stickerCategories;
    final chosen = await showModalBottomSheet<String>(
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
                  '移动表情到分类',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.label_off_outlined),
              title: const Text('默认（未分类）'),
              trailing: sticker.category.trim().isEmpty ? const Icon(Icons.check, size: 18) : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
            for (final c in cats)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(c),
                trailing: sticker.category.trim() == c ? const Icon(Icons.check, size: 18) : null,
                onTap: () => Navigator.pop(ctx, c),
              ),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: const Text('+ 新建分类并移入'),
              onTap: () => Navigator.pop(ctx, '__new__'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    var target = chosen;
    if (chosen == '__new__') {
      final created = await _promptCategoryNameDialog(title: '新建分类并移入');
      if (created == null || created.trim().isEmpty || !mounted) return;
      target = created.trim();
    }
    await widget.client.setCustomStickerCategory(sticker, target);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(target.isEmpty ? '已移回默认分类' : '已移至「$target」')),
    );
  }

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
                '${sticker.hasMeaningfulName ? 'AI 意图名称：「${sticker.semanticName}」' : '尚未命名（建议命名）'} · 分类：${sticker.displayCategory}',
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
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('移动到分类'),
              onTap: () => Navigator.pop(ctx, 'category'),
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
    } else if (action == 'category') {
      await _pickStickerCategory(sticker);
    } else if (action == 'delete') {
      await _confirmDelete(sticker);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final allStickers = widget.client.customStickers;
        final categories = widget.client.stickerCategories;
        final palette = YelingPaletteExtension.of(context);
        final dark = Theme.of(context).brightness == Brightness.dark;

        final validCatSet = categories.toSet();
        var effectiveCat = _selectedCategory;
        if (effectiveCat != _allKey &&
            effectiveCat != _uncategorizedKey &&
            !validCatSet.contains(effectiveCat)) {
          effectiveCat = _allKey;
        }
        final stickers = effectiveCat == _allKey
            ? allStickers
            : effectiveCat == _uncategorizedKey
                ? allStickers.where((s) => s.category.trim().isEmpty).toList()
                : allStickers.where((s) => s.category.trim() == effectiveCat).toList();
        final uncategorizedCount = allStickers.where((s) => s.category.trim().isEmpty).length;
        final activeImportCategory =
            (effectiveCat != _allKey && effectiveCat != _uncategorizedKey) ? effectiveCat : '';

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  Text(
                    '我的表情包 (${allStickers.length})',
                    style: TextStyle(
                      fontSize: 12,
                      color: dark ? Colors.white60 : Colors.black54,
                    ),
                  ),
                  const Spacer(),
                  if (allStickers.isNotEmpty)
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
                    onPressed: () => pickAndAddCustomStickers(
                      context,
                      widget.client,
                      category: activeImportCategory,
                    ),
                    icon: const Icon(Icons.add_photo_alternate_outlined, size: 15),
                    label: Text(
                      activeImportCategory.isNotEmpty ? '导入到$activeImportCategory' : '导入/GIF',
                      style: const TextStyle(fontSize: 12),
                    ),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text('全部 (${allStickers.length})', style: const TextStyle(fontSize: 11.5)),
                      selected: effectiveCat == _allKey,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onSelected: (_) => setState(() => _selectedCategory = _allKey),
                    ),
                  ),
                  for (final cat in categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onLongPress: () => _openCategoryMenu(cat),
                        child: ChoiceChip(
                          label: Text(
                            '$cat (${allStickers.where((s) => s.category.trim() == cat).length})',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: effectiveCat == cat,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onSelected: (_) => setState(() => _selectedCategory = cat),
                        ),
                      ),
                    ),
                  if (categories.isNotEmpty && uncategorizedCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text('默认 ($uncategorizedCount)', style: const TextStyle(fontSize: 11.5)),
                        selected: effectiveCat == _uncategorizedKey,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => setState(() => _selectedCategory = _uncategorizedKey),
                      ),
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.add, size: 14),
                    label: const Text('分类', style: TextStyle(fontSize: 11.5)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: _createAndSelectCategory,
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
                              allStickers.isEmpty
                                  ? '还没有自定义表情包\n点右上角「导入/GIF」添加动图或静图，长按表情可命名与分类'
                                  : '「$effectiveCat」分类下暂无表情\n可长按任意表情选择「移动到分类」或直接点击右上角导入',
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
