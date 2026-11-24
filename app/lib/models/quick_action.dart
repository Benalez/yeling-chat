import 'package:flutter/material.dart';

class QuickAction {
  const QuickAction({
    required this.id,
    required this.label,
    required this.command,
    this.icon = 'bolt',
  });

  final String id;
  final String label;
  final String command;
  final String icon;

  static const List<QuickAction> defaults = [
    QuickAction(
      id: 'voice_status',
      label: '语音状态',
      command: '/语音 状态',
      icon: 'record_voice_over',
    ),
    QuickAction(
      id: 'help',
      label: '帮助指令',
      command: '/help',
      icon: 'help_outline',
    ),
    QuickAction(
      id: 'new_chat',
      label: '开启新对话',
      command: '/reset',
      icon: 'refresh',
    ),
  ];

  static const Map<String, IconData> iconCatalog = {
    'bolt': Icons.bolt_outlined,
    'record_voice_over': Icons.record_voice_over_outlined,
    'help_outline': Icons.help_outline,
    'refresh': Icons.refresh,
    'today': Icons.today_outlined,
    'calendar_view_week': Icons.calendar_view_week_outlined,
    'event_busy': Icons.event_busy_outlined,
    'wb_sunny': Icons.wb_sunny_outlined,
    'music_note': Icons.music_note_outlined,
    'favorite': Icons.favorite_outline,
    'terminal': Icons.terminal_outlined,
    'auto_awesome': Icons.auto_awesome_outlined,
  };

  IconData get iconData => iconCatalog[icon] ?? Icons.bolt_outlined;

  QuickAction copyWith({
    String? id,
    String? label,
    String? command,
    String? icon,
  }) {
    return QuickAction(
      id: id ?? this.id,
      label: label ?? this.label,
      command: command ?? this.command,
      icon: icon ?? this.icon,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'command': command,
        'icon': icon,
      };

  factory QuickAction.fromJson(Map<String, dynamic> json) {
    final label = (json['label'] ?? '').toString().trim();
    final command = (json['command'] ?? '').toString().trim();
    return QuickAction(
      id: (json['id'] ?? 'qa_${label.hashCode}').toString().trim(),
      label: label,
      command: command,
      icon: (json['icon'] ?? 'bolt').toString().trim(),
    );
  }

  static List<QuickAction> parseList(dynamic raw, {bool fallbackToDefaults = true}) {
    if (raw is! List) {
      return fallbackToDefaults ? List<QuickAction>.from(defaults) : const [];
    }
    final items = raw
        .whereType<Map<String, dynamic>>()
        .map(QuickAction.fromJson)
        .where((e) => e.label.isNotEmpty && e.command.isNotEmpty)
        .toList();
    return items;
  }
}
