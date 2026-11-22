import 'dart:convert';
import 'package:flutter/material.dart';

enum AppThemeModeOption {
  system('system', '跟随系统'),
  dark('dark', '深色模式'),
  light('light', '浅色模式');

  const AppThemeModeOption(this.id, this.label);
  final String id;
  final String label;

  ThemeMode toFlutterThemeMode() {
    switch (this) {
      case AppThemeModeOption.system:
        return ThemeMode.system;
      case AppThemeModeOption.dark:
        return ThemeMode.dark;
      case AppThemeModeOption.light:
        return ThemeMode.light;
    }
  }

  static AppThemeModeOption fromId(String? raw) {
    for (final item in AppThemeModeOption.values) {
      if (item.id == raw) return item;
    }
    return AppThemeModeOption.system;
  }
}

class YelingThemePreset {
  const YelingThemePreset({
    required this.id,
    required this.name,
    required this.accentHex,
    required this.secondaryHex,
    required this.darkUserBubbleHex,
    required this.lightUserBubbleHex,
  });

  final String id;
  final String name;
  final int accentHex;
  final int secondaryHex;
  final int darkUserBubbleHex;
  final int lightUserBubbleHex;
}

class YelingThemeConfig {
  const YelingThemeConfig({
    this.mode = AppThemeModeOption.system,
    this.presetId = 'crimson_rose',
    this.accentColorHex = 0xFFE11D48,
    this.secondaryColorHex = 0xFFFB7185,
    this.userBubbleColorHex,
    this.botBubbleColorHex,
    this.chatBackgroundColorHex,
  });

  static const List<YelingThemePreset> presets = [
    YelingThemePreset(
      id: 'crimson_rose',
      name: '绯红夜绫',
      accentHex: 0xFFE11D48,
      secondaryHex: 0xFFFB7185,
      darkUserBubbleHex: 0xFF9F1239,
      lightUserBubbleHex: 0xFFE11D48,
    ),
    YelingThemePreset(
      id: 'sakura_pink',
      name: '樱花微甜',
      accentHex: 0xFFEC4899,
      secondaryHex: 0xFFF472B6,
      darkUserBubbleHex: 0xFF9D174D,
      lightUserBubbleHex: 0xFFDB2777,
    ),
    YelingThemePreset(
      id: 'midnight_violet',
      name: '星夜幻紫',
      accentHex: 0xFF8B5CF6,
      secondaryHex: 0xFFA78BFA,
      darkUserBubbleHex: 0xFF5B21B6,
      lightUserBubbleHex: 0xFF7C3AED,
    ),
    YelingThemePreset(
      id: 'ocean_blue',
      name: '晴空海蓝',
      accentHex: 0xFF2563EB,
      secondaryHex: 0xFF60A5FA,
      darkUserBubbleHex: 0xFF1E40AF,
      lightUserBubbleHex: 0xFF2563EB,
    ),
    YelingThemePreset(
      id: 'emerald_mint',
      name: '薄荷青翠',
      accentHex: 0xFF10B981,
      secondaryHex: 0xFF34D399,
      darkUserBubbleHex: 0xFF065F46,
      lightUserBubbleHex: 0xFF059669,
    ),
    YelingThemePreset(
      id: 'amber_sunset',
      name: '落日琥珀',
      accentHex: 0xFFF59E0B,
      secondaryHex: 0xFFFBBF24,
      darkUserBubbleHex: 0xFFB45309,
      lightUserBubbleHex: 0xFFD97706,
    ),
  ];

  final AppThemeModeOption mode;
  final String presetId;
  final int accentColorHex;
  final int secondaryColorHex;
  final int? userBubbleColorHex;
  final int? botBubbleColorHex;
  final int? chatBackgroundColorHex;

  static YelingThemePreset presetById(String id) {
    for (final p in presets) {
      if (p.id == id) return p;
    }
    return presets.first;
  }

  factory YelingThemeConfig.fromPreset(
    YelingThemePreset preset, {
    AppThemeModeOption mode = AppThemeModeOption.system,
  }) {
    return YelingThemeConfig(
      mode: mode,
      presetId: preset.id,
      accentColorHex: preset.accentHex,
      secondaryColorHex: preset.secondaryHex,
    );
  }

  YelingThemeConfig copyWith({
    AppThemeModeOption? mode,
    String? presetId,
    int? accentColorHex,
    int? secondaryColorHex,
    int? userBubbleColorHex,
    bool clearUserBubble = false,
    int? botBubbleColorHex,
    bool clearBotBubble = false,
    int? chatBackgroundColorHex,
    bool clearChatBackground = false,
  }) {
    return YelingThemeConfig(
      mode: mode ?? this.mode,
      presetId: presetId ?? this.presetId,
      accentColorHex: accentColorHex ?? this.accentColorHex,
      secondaryColorHex: secondaryColorHex ?? this.secondaryColorHex,
      userBubbleColorHex: clearUserBubble ? null : (userBubbleColorHex ?? this.userBubbleColorHex),
      botBubbleColorHex: clearBotBubble ? null : (botBubbleColorHex ?? this.botBubbleColorHex),
      chatBackgroundColorHex:
          clearChatBackground ? null : (chatBackgroundColorHex ?? this.chatBackgroundColorHex),
    );
  }

  Color resolveAccentColor() => Color(accentColorHex);
  Color resolveSecondaryColor() => Color(secondaryColorHex);

  Color resolveUserBubbleColor(Brightness brightness) {
    if (userBubbleColorHex != null) {
      return Color(userBubbleColorHex!);
    }
    if (presetId != 'custom') {
      final preset = presetById(presetId);
      return Color(
        brightness == Brightness.dark ? preset.darkUserBubbleHex : preset.lightUserBubbleHex,
      );
    }
    final accent = Color(accentColorHex);
    return brightness == Brightness.dark
        ? Color.lerp(accent, const Color(0xFF0E1017), 0.35)!
        : accent;
  }

  Color resolveBotBubbleColor(Brightness brightness) {
    if (botBubbleColorHex != null) {
      return Color(botBubbleColorHex!);
    }
    return brightness == Brightness.dark ? const Color(0xFF202534) : Colors.white;
  }

  Color resolveChatBackgroundColor(Brightness brightness) {
    if (chatBackgroundColorHex != null) {
      return Color(chatBackgroundColorHex!);
    }
    return brightness == Brightness.dark ? const Color(0xFF0E1017) : const Color(0xFFF6F7FB);
  }

  static Color readableForegroundFor(Color background) {
    return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
        ? const Color(0xFFF5F6FA)
        : const Color(0xFF181A22);
  }

  static String formatHexRgb(int argb) {
    final rgb = argb & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  static int? parseHexRgb(String input) {
    var clean = input.trim().toUpperCase();
    if (clean.startsWith('#')) {
      clean = clean.substring(1);
    } else if (clean.startsWith('0X')) {
      clean = clean.substring(2);
    }
    if (clean.length == 6) {
      final rgb = int.tryParse(clean, radix: 16);
      if (rgb == null) return null;
      return 0xFF000000 | rgb;
    }
    if (clean.length == 8) {
      return int.tryParse(clean, radix: 16);
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.id,
        'preset_id': presetId,
        'accent_color_hex': accentColorHex,
        'secondary_color_hex': secondaryColorHex,
        if (userBubbleColorHex != null) 'user_bubble_color_hex': userBubbleColorHex,
        if (botBubbleColorHex != null) 'bot_bubble_color_hex': botBubbleColorHex,
        if (chatBackgroundColorHex != null) 'chat_background_color_hex': chatBackgroundColorHex,
      };

  factory YelingThemeConfig.fromJson(Map<String, dynamic> json) {
    return YelingThemeConfig(
      mode: AppThemeModeOption.fromId(json['mode']?.toString()),
      presetId: (json['preset_id'] ?? 'crimson_rose').toString(),
      accentColorHex: (json['accent_color_hex'] as num?)?.toInt() ?? 0xFFE11D48,
      secondaryColorHex: (json['secondary_color_hex'] as num?)?.toInt() ?? 0xFFFB7185,
      userBubbleColorHex: (json['user_bubble_color_hex'] as num?)?.toInt(),
      botBubbleColorHex: (json['bot_bubble_color_hex'] as num?)?.toInt(),
      chatBackgroundColorHex: (json['chat_background_color_hex'] as num?)?.toInt(),
    );
  }

  static YelingThemeConfig decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const YelingThemeConfig();
    }
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return YelingThemeConfig.fromJson(map);
    } catch (_) {
      return const YelingThemeConfig();
    }
  }

  String encode() => jsonEncode(toJson());
}
