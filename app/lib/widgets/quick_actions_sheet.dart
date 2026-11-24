import 'package:flutter/material.dart';

import '../models/quick_action.dart';

/// Shows an interactive sheet to add, edit, or delete customizable slash-command quick actions.
Future<List<QuickAction>?> showQuickActionsEditorSheet(
  BuildContext context, {
  required List<QuickAction> initialActions,
}) async {
  return showModalBottomSheet<List<QuickAction>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _QuickActionsEditorBody(initialActions: initialActions),
  );
}

class _QuickActionsEditorBody extends StatefulWidget {
  const _QuickActionsEditorBody({required this.initialActions});

  final List<QuickAction> initialActions;

  @override
  State<_QuickActionsEditorBody> createState() => _QuickActionsEditorBodyState();
}

class _QuickActionsEditorBodyState extends State<_QuickActionsEditorBody> {
  late List<QuickAction> _items;

  @override
  void initState() {
    super.initState();
    _items = List<QuickAction>.from(widget.initialActions);
  }

  Future<void> _editItem([int? index]) async {
    final existing = index != null ? _items[index] : null;
    final labelCtrl = TextEditingController(text: existing?.label ?? '');
    final cmdCtrl = TextEditingController(text: existing?.command ?? '/');
    var selectedIcon = existing?.icon ?? 'bolt';

    final result = await showDialog<QuickAction>(
      context: context,
      builder: (dlg) => StatefulBuilder(
        builder: (dlg, setDlgState) => AlertDialog(
          title: Text(existing == null ? '新增快捷指令' : '编辑快捷指令'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(
                    labelText: '按钮名称',
                    hintText: '例如：今日课表 / 语音状态',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: cmdCtrl,
                  decoration: const InputDecoration(
                    labelText: '发送内容 / 指令',
                    hintText: '例如：/课表 今天 或 /help',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text('选择图标', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: QuickAction.iconCatalog.entries.map((entry) {
                    final active = selectedIcon == entry.key;
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setDlgState(() => selectedIcon = entry.key),
                      child: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: active
                              ? Theme.of(dlg).colorScheme.primary.withValues(alpha: 0.18)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: active
                                ? Theme.of(dlg).colorScheme.primary
                                : Theme.of(dlg).dividerColor,
                          ),
                        ),
                        child: Icon(entry.value, size: 20),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dlg), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final label = labelCtrl.text.trim();
                final cmd = cmdCtrl.text.trim();
                if (label.isEmpty || cmd.isEmpty) return;
                Navigator.pop(
                  dlg,
                  QuickAction(
                    id: existing?.id ?? 'qa_${DateTime.now().millisecondsSinceEpoch}',
                    label: label,
                    command: cmd,
                    icon: selectedIcon,
                  ),
                );
              },
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );

    labelCtrl.dispose();
    cmdCtrl.dispose();

    if (result == null) return;
    setState(() {
      if (index == null) {
        _items.add(result);
      } else {
        _items[index] = result;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          bottom: MediaQuery.viewInsetsOf(context).bottom + 14,
        ),
        child: SizedBox(
          height: 420,
          child: Column(
            children: [
              Row(
                children: [
                  const Text('自定义快捷指令面板', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _items.length >= 20 ? null : () => _editItem(),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('新增'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _items.isEmpty
                    ? const Center(child: Text('暂无快捷指令，点击右上角「新增」添加'))
                    : ReorderableListView.builder(
                        itemCount: _items.length,
                        onReorder: (oldIndex, newIndex) {
                          setState(() {
                            if (newIndex > oldIndex) newIndex -= 1;
                            final moved = _items.removeAt(oldIndex);
                            _items.insert(newIndex, moved);
                          });
                        },
                        itemBuilder: (ctx, i) {
                          final item = _items[i];
                          return ListTile(
                            key: ValueKey(item.id),
                            leading: Icon(item.iconData),
                            title: Text(item.label),
                            subtitle: Text(item.command, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () => _editItem(i),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 20),
                                  onPressed: () => setState(() => _items.removeAt(i)),
                                ),
                                const Icon(Icons.drag_handle, size: 18),
                              ],
                            ),
                          );
                        },
                      ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: () => setState(() => _items = List<QuickAction>.from(QuickAction.defaults)),
                    child: const Text('恢复默认'),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(context, _items),
                    icon: const Icon(Icons.check),
                    label: const Text('保存并同步'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
