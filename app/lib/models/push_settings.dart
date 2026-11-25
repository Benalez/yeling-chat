class PushSettings {
  const PushSettings({
    this.barkUrl = '',
    this.barkSound = 'minuet',
    this.barkGroup = 'astrchat',
    this.appUrlScheme = 'astrchat://open',
    this.ntfyUrl = '',
    this.ntfyTopic = '',
    this.webhookUrl = '',
    this.offlineGraceSeconds = 1.5,
    this.notifyPreview = true,
  });

  final String barkUrl;
  final String barkSound;
  final String barkGroup;
  final String appUrlScheme;
  final String ntfyUrl;
  final String ntfyTopic;
  final String webhookUrl;
  final double offlineGraceSeconds;
  final bool notifyPreview;

  static const List<String> barkSoundPresets = [
    'minuet',
    'calypso',
    'bell',
    'birdsong',
    'chime',
    'glass',
    'horn',
    'newmail',
    'telegraph',
    'tiptoes',
  ];

  bool get isConfigured =>
      barkUrl.trim().isNotEmpty ||
      (ntfyUrl.trim().isNotEmpty && ntfyTopic.trim().isNotEmpty) ||
      webhookUrl.trim().isNotEmpty;

  PushSettings copyWith({
    String? barkUrl,
    String? barkSound,
    String? barkGroup,
    String? appUrlScheme,
    String? ntfyUrl,
    String? ntfyTopic,
    String? webhookUrl,
    double? offlineGraceSeconds,
    bool? notifyPreview,
  }) {
    return PushSettings(
      barkUrl: barkUrl ?? this.barkUrl,
      barkSound: barkSound ?? this.barkSound,
      barkGroup: barkGroup ?? this.barkGroup,
      appUrlScheme: appUrlScheme ?? this.appUrlScheme,
      ntfyUrl: ntfyUrl ?? this.ntfyUrl,
      ntfyTopic: ntfyTopic ?? this.ntfyTopic,
      webhookUrl: webhookUrl ?? this.webhookUrl,
      offlineGraceSeconds: offlineGraceSeconds ?? this.offlineGraceSeconds,
      notifyPreview: notifyPreview ?? this.notifyPreview,
    );
  }

  static String normalizeBarkUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return trimmed.replaceAll(RegExp(r'/+$'), '');
    }
    final segments = uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
    if (uri.host.toLowerCase() == 'api.day.app' && segments.length > 1) {
      // Users often copy Bark's sample URL like https://api.day.app/<DeviceKey>/这里改成推送内容
      return uri.replace(pathSegments: [segments.first], query: null, fragment: null).toString();
    }
    return trimmed.replaceAll(RegExp(r'/+$'), '');
  }

  Map<String, dynamic> toJson() => {
        'bark_url': normalizeBarkUrl(barkUrl),
        'bark_sound': barkSound.trim().isEmpty ? 'minuet' : barkSound.trim(),
        'bark_group': barkGroup.trim().isEmpty ? 'astrchat' : barkGroup.trim(),
        'app_url_scheme': appUrlScheme.trim().isEmpty ? 'astrchat://open' : appUrlScheme.trim(),
        'ntfy_url': ntfyUrl.trim(),
        'ntfy_topic': ntfyTopic.trim(),
        'webhook_url': webhookUrl.trim(),
        'offline_grace_seconds': offlineGraceSeconds,
        'notify_preview': notifyPreview,
      };

  factory PushSettings.fromJson(Map<String, dynamic> json) {
    return PushSettings(
      barkUrl: (json['bark_url'] ?? '').toString().trim(),
      barkSound: (json['bark_sound'] ?? 'minuet').toString().trim(),
      barkGroup: (json['bark_group'] ?? 'astrchat').toString().trim(),
      appUrlScheme: (json['app_url_scheme'] ?? 'astrchat://open').toString().trim(),
      ntfyUrl: (json['ntfy_url'] ?? '').toString().trim(),
      ntfyTopic: (json['ntfy_topic'] ?? '').toString().trim(),
      webhookUrl: (json['webhook_url'] ?? '').toString().trim(),
      offlineGraceSeconds: (json['offline_grace_seconds'] as num?)?.toDouble() ?? 1.5,
      notifyPreview: json['notify_preview'] != false,
    );
  }
}
