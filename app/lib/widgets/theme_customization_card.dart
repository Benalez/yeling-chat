import 'package:flutter/material.dart';

import '../models/theme_config.dart';

class ThemeCustomizationCard extends StatelessWidget {
  const ThemeCustomizationCard({
    super.key,
    required this.config,
    required this.onChanged,
  });

  final YelingThemeConfig config;
  final ValueChanged<YelingThemeConfig> onChanged;

  static const List<int> _quickSwatches = [
    0xFFE11D48,
    0xFFEC4899,
    0xFF8B5CF6,
    0xFF6366F1,
    0xFF2563EB,
    0xFF0EA5E9,
    0xFF10B981,
    0xFF22C55E,
    0xFFF59E0B,
    0xFFEA580C,
    0xFF9F1239,
    0xFF5B21B6,
    0xFF1E3A8A,
    0xFF065F46,
    0xFF0E1017,
    0xFF181C28,
    0xFFF6F7FB,
    0xFFFFF1F2,
  ];

  Future<void> _editColor({
    required BuildContext context,
    required String title,
    required int currentHex,
    required bool allowReset,
    required ValueChanged<int?> onPick,
  }) async {
    var selectedHex = currentHex;
    final hexCtrl = TextEditingController(text: YelingThemeConfig.formatHexRgb(currentHex));

    final result = await showDialog<_ColorPickOutcome>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final r = (selectedHex >> 16) & 0xFF;
            final g = (selectedHex >> 8) & 0xFF;
            final b = selectedHex & 0xFF;

            void setRgb(int nr, int ng, int nb) {
              final next = (0xFF << 24) | ((nr & 0xFF) << 16) | ((ng & 0xFF) << 8) | (nb & 0xFF);
              setModalState(() {
                selectedHex = next;
                hexCtrl.text = YelingThemeConfig.formatHexRgb(next);
              });
            }

            return AlertDialog(
              title: Text(title),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Color(selectedHex),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.grey.withAlpha(110)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: hexCtrl,
                            decoration: const InputDecoration(
                              labelText: '十六进制颜色 (#RRGGBB)',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (txt) {
                              final parsed = YelingThemeConfig.parseHexRgb(txt);
                              if (parsed != null) {
                                setModalState(() => selectedHex = parsed);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _quickSwatches.map((hex) {
                        final active = (hex & 0x00FFFFFF) == (selectedHex & 0x00FFFFFF);
                        return GestureDetector(
                          onTap: () {
                            setModalState(() {
                              selectedHex = hex;
                              hexCtrl.text = YelingThemeConfig.formatHexRgb(hex);
                            });
                          },
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(hex),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: active ? Theme.of(ctx).colorScheme.primary : Colors.grey.withAlpha(90),
                                width: active ? 2.5 : 1,
                              ),
                            ),
                            child: active
                                ? Icon(
                                    Icons.check,
                                    size: 16,
                                    color: YelingThemeConfig.readableForegroundFor(Color(hex)),
                                  )
                                : null,
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    _RgbSlider(label: 'R', value: r, color: Colors.redAccent, onChanged: (v) => setRgb(v, g, b)),
                    _RgbSlider(label: 'G', value: g, color: Colors.green, onChanged: (v) => setRgb(r, v, b)),
                    _RgbSlider(label: 'B', value: b, color: Colors.blueAccent, onChanged: (v) => setRgb(r, g, v)),
                  ],
                ),
              ),
              actions: [
                if (allowReset)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, const _ColorPickOutcome(reset: true)),
                    child: const Text('恢复默认'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, _ColorPickOutcome(hex: selectedHex)),
                  child: const Text('确定'),
                ),
              ],
            );
          },
        );
      },
    );

    hexCtrl.dispose();
    if (result == null) return;
    if (result.reset) {
      onPick(null);
    } else if (result.hex != null) {
      onPick(result.hex);
    }
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final previewBg = config.resolveChatBackgroundColor(brightness);
    final previewBot = config.resolveBotBubbleColor(brightness);
    final previewUser = config.resolveUserBubbleColor(brightness);
    final accent = config.resolveAccentColor();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('外观模式', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: AppThemeModeOption.values.map((opt) {
            final selected = config.mode == opt;
            return ChoiceChip(
              label: Text(opt.label),
              selected: selected,
              onSelected: (_) => onChanged(config.copyWith(mode: opt)),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        const Text('预设主题配色', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: YelingThemeConfig.presets.map((preset) {
            final active = config.presetId == preset.id;
            return ChoiceChip(
              selected: active,
              onSelected: (_) => onChanged(YelingThemeConfig.fromPreset(preset, mode: config.mode)),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: Color(preset.accentHex),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(preset.name),
                ],
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: previewBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.grey.withAlpha(70)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: previewBot,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '今天心情怎么样呀~',
                    style: TextStyle(
                      fontSize: 13,
                      color: YelingThemeConfig.readableForegroundFor(previewBot),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: previewUser,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '换了新配色，超好看！',
                    style: TextStyle(
                      fontSize: 13,
                      color: YelingThemeConfig.readableForegroundFor(previewUser),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _ColorTile(
          label: '主题强调色',
          subtitle: YelingThemeConfig.formatHexRgb(config.accentColorHex),
          color: accent,
          onTap: () => _editColor(
            context: context,
            title: '自定义主题强调色',
            currentHex: config.accentColorHex,
            allowReset: false,
            onPick: (hex) {
              if (hex == null) return;
              onChanged(
                config.copyWith(
                  presetId: 'custom',
                  accentColorHex: hex,
                  secondaryColorHex: hex,
                ),
              );
            },
          ),
        ),
        _ColorTile(
          label: '我的气泡色',
          subtitle: config.userBubbleColorHex == null
              ? '跟随主题预设'
              : YelingThemeConfig.formatHexRgb(config.userBubbleColorHex!),
          color: previewUser,
          onTap: () => _editColor(
            context: context,
            title: '自定义我的气泡色',
            currentHex: config.userBubbleColorHex ??
                (brightness == Brightness.dark
                    ? YelingThemeConfig.presetById(config.presetId).darkUserBubbleHex
                    : YelingThemeConfig.presetById(config.presetId).lightUserBubbleHex),
            allowReset: true,
            onPick: (hex) {
              onChanged(
                hex == null
                    ? config.copyWith(clearUserBubble: true)
                    : config.copyWith(presetId: 'custom', userBubbleColorHex: hex),
              );
            },
          ),
        ),
        _ColorTile(
          label: '夜绫气泡色',
          subtitle: config.botBubbleColorHex == null
              ? '跟随系统默认'
              : YelingThemeConfig.formatHexRgb(config.botBubbleColorHex!),
          color: previewBot,
          onTap: () => _editColor(
            context: context,
            title: '自定义夜绫气泡色',
            currentHex: config.botBubbleColorHex ??
                (brightness == Brightness.dark ? 0xFF202534 : 0xFFFFFFFF),
            allowReset: true,
            onPick: (hex) {
              onChanged(
                hex == null
                    ? config.copyWith(clearBotBubble: true)
                    : config.copyWith(botBubbleColorHex: hex),
              );
            },
          ),
        ),
        _ColorTile(
          label: '聊天背景底色',
          subtitle: config.chatBackgroundColorHex == null
              ? '跟随系统默认'
              : YelingThemeConfig.formatHexRgb(config.chatBackgroundColorHex!),
          color: previewBg,
          onTap: () => _editColor(
            context: context,
            title: '自定义聊天背景底色',
            currentHex: config.chatBackgroundColorHex ??
                (brightness == Brightness.dark ? 0xFF0E1017 : 0xFFF6F7FB),
            allowReset: true,
            onPick: (hex) {
              onChanged(
                hex == null
                    ? config.copyWith(clearChatBackground: true)
                    : config.copyWith(chatBackgroundColorHex: hex),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => onChanged(const YelingThemeConfig()),
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('一键恢复默认配色'),
          ),
        ),
      ],
    );
  }
}

class _ColorPickOutcome {
  const _ColorPickOutcome({this.hex, this.reset = false});
  final int? hex;
  final bool reset;
}

class _ColorTile extends StatelessWidget {
  const _ColorTile({
    required this.label,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  final String label;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.grey.withAlpha(110)),
        ),
      ),
      onTap: onTap,
    );
  }
}

class _RgbSlider extends StatelessWidget {
  const _RgbSlider({
    required this.label,
    required this.value,
    required this.color,
    required this.onChanged,
  });

  final String label;
  final int value;
  final Color color;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 18,
          child: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            min: 0,
            max: 255,
            activeColor: color,
            onChanged: (v) => onChanged(v.round()),
          ),
        ),
        SizedBox(
          width: 32,
          child: Text('$value', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12)),
        ),
      ],
    );
  }
}
