import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/push_settings.dart';
import '../models/server_profile.dart';
import '../models/theme_config.dart';
import '../services/gateway_client.dart';
import '../services/notification_service.dart';
import '../theme/yeling_theme.dart';
import '../widgets/custom_sticker_sheet.dart';
import '../widgets/proactive_test_sheet.dart';
import '../widgets/quick_actions_sheet.dart';
import '../widgets/theme_customization_card.dart';
import '../widgets/yeling_avatar.dart';
import 'health_sync_screen.dart';
import 'pairing_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.profiles,
    required this.activeProfile,
    required this.gateway,
    required this.onSelectProfile,
    required this.onUpsertProfile,
    required this.onDeleteProfile,
  });

  final List<ServerProfile> profiles;
  final ServerProfile activeProfile;
  final GatewayClient gateway;
  final Future<void> Function(ServerProfile profile) onSelectProfile;
  final Future<void> Function(ServerProfile profile) onUpsertProfile;
  final Future<void> Function(String profileId) onDeleteProfile;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late ServerProfile _activeProfile;
  late List<ServerProfile> _profiles;

  String _pairUri = '';
  bool _loadingRemote = true;
  PushSettings _pushSettings = const PushSettings();
  Map<String, dynamic>? _latestHealth;
  bool _localNotifyEnabled = true;
  bool _localPermGranted = false;
  bool _iosKeepAlive = false;
  bool _androidKeepAlive = true;

  @override
  void initState() {
    super.initState();
    _activeProfile = widget.activeProfile;
    _profiles = List<ServerProfile>.of(widget.profiles);
    _pairUri = _activeProfile.toPairingUri();
    _localNotifyEnabled = NotificationService.instance.enabled;
    _iosKeepAlive = NotificationService.instance.iosPersistentKeepAlive;
    _androidKeepAlive = NotificationService.instance.androidBackgroundKeepAlive;
    _refreshLocalPerm();
    _loadRemoteSettings();
  }

  Future<void> _refreshLocalPerm() async {
    await NotificationService.instance.init();
    final ok = await NotificationService.instance.isPermissionGranted();
    if (!mounted) return;
    setState(() {
      _localNotifyEnabled = NotificationService.instance.enabled;
      _localPermGranted = ok;
      _iosKeepAlive = NotificationService.instance.iosPersistentKeepAlive;
      _androidKeepAlive = NotificationService.instance.androidBackgroundKeepAlive;
    });
  }

  Future<void> _loadRemoteSettings({bool showSpinner = false}) async {
    if (showSpinner && mounted) {
      setState(() => _loadingRemote = true);
    }
    final pairFuture = widget.gateway.fetchPairing();
    final pushFuture = widget.gateway.fetchPushSettings();
    final healthFuture = widget.gateway.fetchLatestHealth();

    final pairRes = await pairFuture;
    final pushCfg = await pushFuture;
    final healthRes = await healthFuture;
    if (!mounted) return;

    setState(() {
      final serverUri = (pairRes?['astrchat_uri'] ?? pairRes?['uri'] ?? '').toString();
      _pairUri = serverUri.isNotEmpty ? serverUri : _activeProfile.toPairingUri();
      if (pushCfg != null) {
        _pushSettings = pushCfg;
      }
      _latestHealth = healthRes;
      _loadingRemote = false;
    });
  }

  Future<void> _handleUpsertProfile(ServerProfile updated) async {
    await widget.onUpsertProfile(updated);
    if (!mounted) return;
    setState(() {
      final idx = _profiles.indexWhere((p) => p.id == updated.id);
      if (idx >= 0) {
        _profiles[idx] = updated;
      } else {
        _profiles.add(updated);
      }
      if (_activeProfile.id == updated.id || _profiles.length == 1) {
        _activeProfile = updated;
        _pairUri = updated.toPairingUri();
      }
    });
  }

  Future<void> _handleSelectProfile(ServerProfile prof) async {
    await widget.onSelectProfile(prof);
    if (!mounted) return;
    setState(() {
      _activeProfile = prof;
      _pairUri = prof.toPairingUri();
    });
    _loadRemoteSettings(showSpinner: true);
  }

  Future<void> _handleDeleteProfile(String profileId) async {
    await widget.onDeleteProfile(profileId);
    if (!mounted) return;
    setState(() {
      _profiles.removeWhere((p) => p.id == profileId);
      if (_activeProfile.id == profileId && _profiles.isNotEmpty) {
        _activeProfile = _profiles.first;
        _pairUri = _activeProfile.toPairingUri();
      }
    });
    if (_profiles.isNotEmpty) {
      _loadRemoteSettings(showSpinner: true);
    }
  }

  String _hostLabel(ServerProfile prof) {
    if (prof.isDemo) return '本地体验模式';
    final uri = Uri.tryParse(prof.httpBaseUrl);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.hasPort && uri.port != 80 && uri.port != 443
          ? '${uri.host}:${uri.port}'
          : uri.host;
    }
    return prof.httpBaseUrl;
  }

  String _pushSummary() {
    if (!kIsWeb && Platform.isIOS && _iosKeepAlive) {
      final soundName = NotificationService.instance.localSound == 'default' ? '默认音' : 'Calypso';
      return '后台常驻 · $soundName';
    }
    if (!kIsWeb && Platform.isAndroid) {
      final soundName = NotificationService.instance.localSound == 'default' ? '默认音' : 'Calypso';
      return _androidKeepAlive ? '后台保活 + 震动 · $soundName' : '锁屏震动 · $soundName';
    }
    if (_loadingRemote) return '同步中…';
    if (_pushSettings.barkUrl.isNotEmpty) {
      final sound = _pushSettings.barkSound.isNotEmpty ? ' · ${_pushSettings.barkSound}' : '';
      return 'Bark$sound';
    }
    if (_pushSettings.ntfyTopic.isNotEmpty) return 'ntfy 已开启';
    if (_pushSettings.webhookUrl.isNotEmpty) return 'Webhook 已开启';
    if (_localNotifyEnabled && _localPermGranted) return '仅本机通知';
    if (_localNotifyEnabled) return '待授权';
    return '未开启';
  }

  String _healthSummary() {
    final h = _latestHealth;
    if (h == null) return '未同步';
    final parts = <String>[];
    if (h['steps'] != null) parts.add('${h['steps']}步');
    if (h['sleep_hours'] != null) parts.add('${h['sleep_hours']}h睡眠');
    if (parts.isEmpty && (h['latest_bpm'] ?? h['resting_bpm']) != null) {
      parts.add('${h['latest_bpm'] ?? h['resting_bpm']} bpm');
    }
    return parts.isEmpty ? '已同步' : parts.join(' · ');
  }

  String _themeSummary(YelingThemeConfig cfg) {
    final name = cfg.presetId == 'custom'
        ? '自定义'
        : YelingThemeConfig.presetById(cfg.presetId).name;
    return '$name · ${cfg.mode.label}';
  }

  Future<void> _openIdentityPage() async {
    final updated = await Navigator.of(context).push<ServerProfile>(
      MaterialPageRoute(
        builder: (_) => _IdentitySettingsPage(
          activeProfile: _activeProfile,
          gateway: widget.gateway,
          onUpsertProfile: _handleUpsertProfile,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _activeProfile = updated);
    }
  }

  Future<void> _openNotificationPage() async {
    final updated = await Navigator.of(context).push<PushSettings>(
      MaterialPageRoute(
        builder: (_) => _NotificationSettingsPage(
          activeProfile: _activeProfile,
          gateway: widget.gateway,
          initialSettings: _pushSettings,
          initialLocalEnabled: _localNotifyEnabled,
          initialPermGranted: _localPermGranted,
        ),
      ),
    );
    await _refreshLocalPerm();
    if (updated != null && mounted) {
      setState(() => _pushSettings = updated);
    }
  }

  Future<void> _openThemePage(YelingThemeController? themeCtrl) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _ThemeSettingsPage(themeCtrl: themeCtrl),
      ),
    );
  }

  Future<void> _openStickersPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _StickersSettingsPage(gateway: widget.gateway),
      ),
    );
  }

  Future<void> _editQuickActions() async {
    final updated = await showQuickActionsEditorSheet(
      context,
      initialActions: _activeProfile.quickActions,
    );
    if (updated == null || !mounted) return;
    await _handleUpsertProfile(_activeProfile.copyWith(quickActions: updated));
    await widget.gateway.updateRemoteProfile(quickActions: updated);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('快捷指令已保存')),
    );
  }

  Future<void> _openHealthPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => HealthSyncScreen(
          profile: _activeProfile,
          gateway: widget.gateway,
          initialHealth: _latestHealth,
        ),
      ),
    );
    final refreshed = await widget.gateway.fetchLatestHealth();
    if (mounted) {
      setState(() => _latestHealth = refreshed);
    }
  }

  Future<void> _openConnectionPage() async {
    final poppedAll = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _ConnectionSettingsPage(
          profiles: _profiles,
          activeProfile: _activeProfile,
          pairUri: _pairUri,
          onSelectProfile: _handleSelectProfile,
          onUpsertProfile: _handleUpsertProfile,
          onDeleteProfile: _handleDeleteProfile,
        ),
      ),
    );
    if (poppedAll == true && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _clearMediaCache() async {
    final messenger = ScaffoldMessenger.of(context);
    await widget.gateway.store.clearMediaCache(_activeProfile.id);
    if (!mounted) return;
    messenger.showSnackBar(
      const SnackBar(content: Text('已清理本地图片与语音缓存')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeProfile;
    final themeCtrl = YelingThemeScope.maybeOf(context);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              // Compact Profile Header Card
              ListenableBuilder(
                listenable: widget.gateway,
                builder: (context, _) {
                  final wsOk = widget.gateway.wsConnected;
                  final obOk = widget.gateway.onebotConnected;
                  final dotColor = active.isDemo
                      ? cs.primary
                      : ((wsOk && obOk)
                          ? Colors.greenAccent.shade400
                          : (wsOk ? Colors.amber : Colors.redAccent));
                  final statusText = active.isDemo
                      ? '本地体验模式'
                      : '${(wsOk && obOk) ? '在线' : (wsOk ? '网关已连' : '连接中')} · ${_hostLabel(active)}';

                  return Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: _openIdentityPage,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        child: Row(
                          children: [
                            YelingAvatar(
                              avatarBytes: widget.gateway.botAvatarBytes,
                              fallbackText: active.botName,
                              radius: 26,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          active.botName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '· 我：${active.userName}',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: cs.onSurface.withValues(alpha: 0.56),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        margin: const EdgeInsets.only(right: 6),
                                        decoration: BoxDecoration(
                                          color: dotColor,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      Expanded(
                                        child: Text(
                                          statusText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: cs.onSurface.withValues(alpha: 0.65),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: cs.onSurface.withValues(alpha: 0.38),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),

              if (active.isDemo) ...[
                const SizedBox(height: 12),
                Card(
                  margin: EdgeInsets.zero,
                  color: cs.primaryContainer.withValues(alpha: 0.4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Icon(Icons.science_outlined, size: 18, color: cs.primary),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            '当前为本地体验模式',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ),
                        TextButton(
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            await widget.gateway.resetDemoConversation();
                            if (!mounted) return;
                            messenger.showSnackBar(const SnackBar(content: Text('已重置演示对话')));
                          },
                          child: const Text('重置'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          ),
                          onPressed: () {
                            final nav = Navigator.of(context);
                            nav.push(
                              MaterialPageRoute(
                                builder: (_) => PairingScreen(
                                  onSave: (p) async {
                                    await _handleUpsertProfile(p);
                                    if (nav.mounted) {
                                      nav.popUntil((route) => route.isFirst);
                                    }
                                  },
                                ),
                              ),
                            );
                          },
                          child: const Text('连接网关'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              // Group 1: Chat & Appearance
              const _SettingsSectionHeader('聊天与外观'),
              _SettingsGroupCard(
                children: [
                  if (themeCtrl != null)
                    ValueListenableBuilder<YelingThemeConfig>(
                      valueListenable: themeCtrl,
                      builder: (context, cfg, _) => _SettingsMenuTile(
                        icon: Icons.palette_outlined,
                        iconColor: cs.primary,
                        title: '外观与主题',
                        trailingText: _themeSummary(cfg),
                        onTap: () => _openThemePage(themeCtrl),
                      ),
                    )
                  else
                    _SettingsMenuTile(
                      icon: Icons.palette_outlined,
                      iconColor: cs.primary,
                      title: '外观与主题',
                      onTap: () => _openThemePage(null),
                    ),
                  ListenableBuilder(
                    listenable: widget.gateway,
                    builder: (context, _) => _SettingsMenuTile(
                      icon: Icons.emoji_emotions_outlined,
                      iconColor: const Color(0xFFF59E0B),
                      title: '自定义表情包',
                      trailingText: '${widget.gateway.customStickers.length} 个',
                      onTap: _openStickersPage,
                    ),
                  ),
                  _SettingsMenuTile(
                    icon: Icons.bolt_rounded,
                    iconColor: const Color(0xFF3B82F6),
                    title: '快捷指令',
                    trailingText: '${active.quickActions.length} 项',
                    onTap: _editQuickActions,
                  ),
                ],
              ),

              // Group 2: Notifications, Health & Connection
              const _SettingsSectionHeader('通知与连接'),
              _SettingsGroupCard(
                children: [
                  _SettingsMenuTile(
                    icon: Icons.notifications_active_outlined,
                    iconColor: const Color(0xFFEF4444),
                    title: '消息通知与推送',
                    trailingText: _pushSummary(),
                    onTap: _openNotificationPage,
                  ),
                  _SettingsMenuTile(
                    icon: Icons.watch_rounded,
                    iconColor: const Color(0xFF10B981),
                    title: '手环与手表健康',
                    trailingText: _healthSummary(),
                    onTap: _openHealthPage,
                  ),
                  _SettingsMenuTile(
                    icon: Icons.hub_outlined,
                    iconColor: const Color(0xFF6366F1),
                    title: '网关与跨设备配对',
                    trailingText: _profiles.length > 1
                        ? '${_profiles.length} 个配置'
                        : _hostLabel(active),
                    onTap: _openConnectionPage,
                  ),
                ],
              ),

              // Group 3: Storage
              const _SettingsSectionHeader('存储'),
              _SettingsGroupCard(
                children: [
                  _SettingsMenuTile(
                    icon: Icons.cleaning_services_outlined,
                    iconColor: const Color(0xFF64748B),
                    title: '清理本地媒体缓存',
                    trailingText: '图片与语音',
                    showChevron: false,
                    onTap: _clearMediaCache,
                  ),
                ],
              ),

              const SizedBox(height: 22),
              Center(
                child: Text(
                  'AstrChat · v0.7.0',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withValues(alpha: 0.4),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Shared Clean Grouped UI Primitives
// ============================================================================

class _SettingsSectionHeader extends StatelessWidget {
  const _SettingsSectionHeader(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 18, 6, 7),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.56),
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final dividerColor = Theme.of(context).dividerColor.withValues(alpha: 0.22);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(height: 1, thickness: 0.6, indent: 56, color: dividerColor),
          ],
        ],
      ),
    );
  }
}

class _SettingsMenuTile extends StatelessWidget {
  const _SettingsMenuTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.onTap,
    this.trailingText,
    this.showChevron = true,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? trailingText;
  final bool showChevron;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.52);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 18, color: iconColor),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
              ),
            ),
            if (trailingText != null && trailingText!.isNotEmpty) ...[
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  trailingText!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 13, color: muted),
                ),
              ),
            ],
            if (showChevron) ...[
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 20, color: muted),
            ],
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// Sub-page 1: Partner & User Identity
// ============================================================================

class _IdentitySettingsPage extends StatefulWidget {
  const _IdentitySettingsPage({
    required this.activeProfile,
    required this.gateway,
    required this.onUpsertProfile,
  });

  final ServerProfile activeProfile;
  final GatewayClient gateway;
  final Future<void> Function(ServerProfile profile) onUpsertProfile;

  @override
  State<_IdentitySettingsPage> createState() => _IdentitySettingsPageState();
}

class _IdentitySettingsPageState extends State<_IdentitySettingsPage> {
  late final TextEditingController _botNameCtrl;
  late final TextEditingController _userNameCtrl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _botNameCtrl = TextEditingController(text: widget.activeProfile.botName);
    _userNameCtrl = TextEditingController(text: widget.activeProfile.userName);
  }

  @override
  void dispose() {
    _botNameCtrl.dispose();
    _userNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final bot = _botNameCtrl.text.trim();
    final user = _userNameCtrl.text.trim();
    if (bot.isEmpty || user.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('伙伴昵称和我的昵称均不能为空')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final remote = await widget.gateway.updateRemoteProfile(botName: bot, userName: user);
      final updated = (remote ?? widget.activeProfile).copyWith(
        botName: bot,
        userName: user,
      );
      await widget.onUpsertProfile(updated);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.activeProfile.isDemo
                ? '已保存本地昵称'
                : (remote != null ? '已保存并同步到云端' : '已在本地保存（网关暂未连通）'),
          ),
        ),
      );
      Navigator.of(context).pop(updated);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.activeProfile;
    return Scaffold(
      appBar: AppBar(title: const Text('伙伴与个人形象')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListenableBuilder(
            listenable: widget.gateway,
            builder: (context, _) {
              final hasBotAv = widget.gateway.botAvatarBytes != null;
              final hasUserAv = widget.gateway.userAvatarBytes != null;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              GestureDetector(
                                onTap: () => showRoleAvatarSheet(
                                  context,
                                  widget.gateway,
                                  _botNameCtrl.text.trim().isEmpty
                                      ? active.botName
                                      : _botNameCtrl.text.trim(),
                                  role: 'bot',
                                ),
                                child: YelingAvatar(
                                  avatarBytes: widget.gateway.botAvatarBytes,
                                  fallbackText: active.botName,
                                  radius: 28,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: TextField(
                                  controller: _botNameCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'AI 伙伴昵称',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '更换头像',
                                onPressed: () => pickAndUploadAvatar(context, widget.gateway, role: 'bot'),
                                icon: const Icon(Icons.photo_library_outlined),
                              ),
                              if (hasBotAv)
                                IconButton(
                                  tooltip: '恢复默认',
                                  onPressed: () => resetRoleAvatar(context, widget.gateway, role: 'bot'),
                                  icon: const Icon(Icons.restart_alt),
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              GestureDetector(
                                onTap: () => showRoleAvatarSheet(
                                  context,
                                  widget.gateway,
                                  _userNameCtrl.text.trim().isEmpty
                                      ? active.userName
                                      : _userNameCtrl.text.trim(),
                                  role: 'user',
                                ),
                                child: YelingAvatar(
                                  avatarBytes: widget.gateway.userAvatarBytes,
                                  fallbackText: active.userName,
                                  radius: 28,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: TextField(
                                  controller: _userNameCtrl,
                                  decoration: const InputDecoration(
                                    labelText: '我的昵称',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '更换头像',
                                onPressed: () => pickAndUploadAvatar(context, widget.gateway, role: 'user'),
                                icon: const Icon(Icons.photo_library_outlined),
                              ),
                              if (hasUserAv)
                                IconButton(
                                  tooltip: '恢复默认',
                                  onPressed: () => resetRoleAvatar(context, widget.gateway, role: 'user'),
                                  icon: const Icon(Icons.restart_alt),
                                ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _saving ? null : _save,
                              child: Text(
                                _saving
                                    ? '保存中…'
                                    : (active.isDemo ? '保存昵称' : '保存并同步到云端'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Sub-page 2: Notifications & Offline Push
// ============================================================================

class _NotificationSettingsPage extends StatefulWidget {
  const _NotificationSettingsPage({
    required this.activeProfile,
    required this.gateway,
    required this.initialSettings,
    required this.initialLocalEnabled,
    required this.initialPermGranted,
  });

  final ServerProfile activeProfile;
  final GatewayClient gateway;
  final PushSettings initialSettings;
  final bool initialLocalEnabled;
  final bool initialPermGranted;

  @override
  State<_NotificationSettingsPage> createState() => _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<_NotificationSettingsPage>
    with WidgetsBindingObserver {
  late final TextEditingController _barkUrlCtrl;
  late final TextEditingController _barkGroupCtrl;
  late final TextEditingController _ntfyUrlCtrl;
  late final TextEditingController _ntfyTopicCtrl;
  late final TextEditingController _webhookUrlCtrl;

  late String _barkSound;
  late bool _notifyPreview;
  late double _offlineGraceSec;
  late bool _localNotifyEnabled;
  late bool _localPermGranted;
  late String _localSound;
  late bool _iosKeepAlive;
  late bool _androidKeepAlive;
  bool _androidBatteryIgnored = true;
  Map<String, dynamic> _androidDiag = const {};
  bool _lockTestScheduled = false;
  bool _saving = false;

  bool get _isIos => !kIsWeb && Platform.isIOS;
  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final cfg = widget.initialSettings;
    _barkUrlCtrl = TextEditingController(text: cfg.barkUrl);
    _barkGroupCtrl = TextEditingController(text: cfg.barkGroup);
    _ntfyUrlCtrl = TextEditingController(text: cfg.ntfyUrl);
    _ntfyTopicCtrl = TextEditingController(text: cfg.ntfyTopic);
    _webhookUrlCtrl = TextEditingController(text: cfg.webhookUrl);
    _barkSound = PushSettings.barkSoundPresets.contains(cfg.barkSound)
        ? cfg.barkSound
        : 'minuet';
    _notifyPreview = cfg.notifyPreview;
    _offlineGraceSec = cfg.offlineGraceSeconds;
    _localNotifyEnabled = widget.initialLocalEnabled;
    _localPermGranted = widget.initialPermGranted;
    _localSound = NotificationService.instance.localSound == 'default' ? 'default' : 'calypso';
    _iosKeepAlive = NotificationService.instance.iosPersistentKeepAlive;
    _androidKeepAlive = NotificationService.instance.androidBackgroundKeepAlive;
    if (_isAndroid) {
      _refreshAndroidBatteryStatus();
    }
  }

  Future<void> _refreshAndroidBatteryStatus() async {
    final ignoredFuture = NotificationService.instance.isAndroidBatteryOptimizationIgnored();
    final diagFuture = NotificationService.instance.getAndroidNotificationDiagnostics();
    final permFuture = NotificationService.instance.isPermissionGranted();
    final ignored = await ignoredFuture;
    final diag = await diagFuture;
    final perm = await permFuture;
    if (!mounted) return;
    setState(() {
      _androidBatteryIgnored = ignored;
      _androidDiag = diag;
      _localPermGranted = perm;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isAndroid) {
      _refreshAndroidBatteryStatus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _barkUrlCtrl.dispose();
    _barkGroupCtrl.dispose();
    _ntfyUrlCtrl.dispose();
    _ntfyTopicCtrl.dispose();
    _webhookUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final normalizedBark = PushSettings.normalizeBarkUrl(_barkUrlCtrl.text);
      if (normalizedBark != _barkUrlCtrl.text.trim()) {
        _barkUrlCtrl.text = normalizedBark;
      }
      final settings = PushSettings(
        barkUrl: normalizedBark,
        barkSound: _barkSound,
        barkGroup: _barkGroupCtrl.text.trim().isEmpty ? 'astrchat' : _barkGroupCtrl.text.trim(),
        appUrlScheme: 'astrchat://open',
        ntfyUrl: _ntfyUrlCtrl.text.trim(),
        ntfyTopic: _ntfyTopicCtrl.text.trim(),
        webhookUrl: _webhookUrlCtrl.text.trim(),
        offlineGraceSeconds: _offlineGraceSec,
        notifyPreview: _notifyPreview,
      );
      await NotificationService.instance.setShowPreview(_notifyPreview);
      final ok = await widget.gateway.updatePushSettings(settings);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.activeProfile.isDemo
                ? '已暂存推送配置'
                : (ok ? '推送配置已同步到网关' : '保存失败，请检查网络连接'),
          ),
        ),
      );
      if (ok || widget.activeProfile.isDemo) {
        Navigator.of(context).pop(settings);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testRemotePush() async {
    final res = await widget.gateway.testPush();
    if (!mounted) return;
    final ok = res['ok'] == true;
    final isDemo = res['demo'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isDemo
              ? '本地体验模式：已模拟推送通知'
              : (ok ? '已触发远程测试推送，请留意通知横幅' : '未配置或触发失败：${res['detail'] ?? ''}'),
        ),
      ),
    );
  }

  void _showBarkGuideDialog() {
    showDialog<void>(
      context: context,
      builder: (dlg) => AlertDialog(
        title: const Text('Bark 1 分钟配置指南'),
        content: const Text(
          '1. 在 App Store 安装开源免费的「Bark」并允许通知\n'
          '2. 打开 Bark 复制推送地址（如 https://api.day.app/你的Key）\n'
          '3. 粘贴到「Bark 推送地址」→ 保存配置 → 点「测试推送」\n\n'
          '之后 App 退后台或锁屏也能通过苹果 APNs 通道实时收到主动消息，点通知可直接跳回 AstrChat。',
          style: TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dlg),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _buildBarkFields() {
    return Column(
      children: [
        TextField(
          controller: _barkUrlCtrl,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Bark 推送地址',
            hintText: 'https://api.day.app/YourKey',
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: '配置说明',
              icon: const Icon(Icons.help_outline_rounded, size: 20),
              onPressed: _showBarkGuideDialog,
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('bark_sound_$_barkSound'),
                initialValue: _barkSound,
                decoration: const InputDecoration(
                  labelText: '提示音',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: PushSettings.barkSoundPresets
                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _barkSound = v);
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _barkGroupCtrl,
                decoration: const InputDecoration(
                  labelText: '分组',
                  hintText: 'astrchat',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildNtfyFields() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _ntfyUrlCtrl,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'ntfy 服务地址',
              hintText: 'https://ntfy.sh',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: _ntfyTopicCtrl,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'ntfy Topic',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWebhookField() {
    return TextField(
      controller: _webhookUrlCtrl,
      autocorrect: false,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(
        labelText: '通用 Webhook（Gotify / Server酱 / PushPlus）',
        hintText: 'https://push.example.com/message?token=xxx',
        isDense: true,
        border: OutlineInputBorder(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasOtherOnIos = _ntfyTopicCtrl.text.trim().isNotEmpty ||
        _webhookUrlCtrl.text.trim().isNotEmpty;
    final hasOtherOnNonIos = _barkUrlCtrl.text.trim().isNotEmpty ||
        _webhookUrlCtrl.text.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(title: const Text('消息通知与推送')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              if (_isIos) ...[
                const _SettingsSectionHeader('iOS 后台运行与推送模式'),
                Card(
                  margin: EdgeInsets.zero,
                  color: _iosKeepAlive ? cs.primaryContainer.withValues(alpha: 0.34) : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            '软件后台常驻推送（不用 Bark）',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            _iosKeepAlive
                                ? '已开启：App 常驻后台，直接用本机通知与 Calypso 铃声（点通知直达聊天，不经过 Bark；退后台自动降频省电）'
                                : '已关闭：当前使用下方 Bark 推送（最省电，打开即可切换为软件自身推送）',
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withValues(alpha: 0.72),
                            ),
                          ),
                          value: _iosKeepAlive,
                          onChanged: (v) async {
                            final messenger = ScaffoldMessenger.of(context);
                            final ok = await NotificationService.instance.setIosPersistentKeepAlive(v);
                            final perm = await NotificationService.instance.isPermissionGranted();
                            widget.gateway.syncBackgroundKeepAliveState();
                            if (!mounted) return;
                            setState(() {
                              _iosKeepAlive = v;
                              _localNotifyEnabled = NotificationService.instance.enabled;
                              _localPermGranted = perm;
                            });
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(
                                  v
                                      ? (ok
                                          ? '已开启后台常驻：将使用软件自身推送与铃声（请勿手动划掉 App 后台）'
                                          : '已开启开关，但未找到保活音频资源')
                                      : '已关闭后台常驻：已切回 Bark 省电推送',
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (_isAndroid) ...[
                const _SettingsSectionHeader('Android 后台保活与锁屏震动'),
                Card(
                  margin: EdgeInsets.zero,
                  color: _androidKeepAlive ? cs.primaryContainer.withValues(alpha: 0.28) : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            '后台消息守护服务（防杀后台断连）',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            _androidKeepAlive
                                ? '已开启：切出或锁屏时保持连接与 CPU/Wi-Fi 唤醒，来消息强制通知震动与亮屏'
                                : '已关闭：切出 App 后系统可能冻结网络，导致锁屏漏收消息通知',
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurface.withValues(alpha: 0.72),
                            ),
                          ),
                          value: _androidKeepAlive,
                          onChanged: (v) async {
                            final messenger = ScaffoldMessenger.of(context);
                            final ok = await NotificationService.instance.setAndroidBackgroundKeepAlive(v);
                            widget.gateway.syncBackgroundKeepAliveState();
                            await _refreshAndroidBatteryStatus();
                            if (!mounted) return;
                            setState(() {
                              _androidKeepAlive = v;
                              _localNotifyEnabled = NotificationService.instance.enabled;
                            });
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(
                                  v
                                      ? (ok ? '已启动 Android 后台保活守护服务' : '已开启配置，请确保已授予通知权限')
                                      : '已停止后台保活守护服务',
                                ),
                              ),
                            );
                          },
                        ),
                        if (_androidDiag.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '设备：${_androidDiag['manufacturer'] ?? ''} ${_androidDiag['model'] ?? ''}'
                                  '${(_androidDiag['romInfo'] ?? '').toString().isNotEmpty ? ' · ${_androidDiag['romInfo']}' : ''}',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '守护服务：${_androidDiag['keepAliveRunning'] == true ? '运行中 ✓' : '未运行'} · '
                                  '电池白名单：${_androidBatteryIgnored ? '已放行 ✓' : '未放行'} · '
                                  '渠道振动：${_androidDiag['channelVibrationEnabled'] == true ? '已启用 ✓' : '待触发建道'}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurface.withValues(alpha: 0.78),
                                  ),
                                ),
                                if (_androidDiag['isXiaomi'] == true) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    '小米 / HyperOS 必查：点下面「锁屏与震动通知设置」确认【允许锁屏通知】【允许悬浮通知】【允许振动】均已打开，并将「省电策略」设为「无限制」+ 开启【自启动】。',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 1.38,
                                      color: cs.primary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () async {
                                await NotificationService.instance.openAndroidNotificationSettings();
                              },
                              icon: const Icon(Icons.notifications_active_outlined, size: 17),
                              label: const Text('锁屏与震动通知设置'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await NotificationService.instance.openAndroidBatterySettings();
                              },
                              icon: Icon(
                                _androidBatteryIgnored
                                    ? Icons.verified_outlined
                                    : Icons.battery_saver_rounded,
                                size: 17,
                              ),
                              label: Text(_androidBatteryIgnored ? '省电策略（已放行）' : '省电无限制（必开）'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await NotificationService.instance.openAndroidAutoStartSettings();
                              },
                              icon: const Icon(Icons.rocket_launch_outlined, size: 17),
                              label: const Text('自启动权限'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _lockTestScheduled
                                  ? null
                                  : () async {
                                      final messenger = ScaffoldMessenger.of(context);
                                      setState(() => _lockTestScheduled = true);
                                      messenger.showSnackBar(
                                        const SnackBar(
                                          content: Text('请立即按电源键锁屏，5 秒后将触发锁屏通知、响铃与震动'),
                                          duration: Duration(seconds: 4),
                                        ),
                                      );
                                      await Future<void>.delayed(const Duration(seconds: 5));
                                      await NotificationService.instance.showNotification(
                                        title: widget.activeProfile.botName,
                                        body: '锁屏通知与震动测试成功 ✨',
                                        ignoreEnabledToggle: true,
                                      );
                                      if (mounted) {
                                        setState(() => _lockTestScheduled = false);
                                      }
                                    },
                              icon: const Icon(Icons.lock_clock_outlined, size: 17),
                              label: Text(_lockTestScheduled ? '5秒后触发…' : '5秒锁屏测试'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              // Card 1: Local Notifications
              const _SettingsSectionHeader('本机通知与铃声'),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('系统通知横幅', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                        subtitle: Text(
                          '${NotificationService.instance.platformLabel} · ${_localPermGranted ? '权限已授权' : '未授权'}',
                          style: TextStyle(
                            fontSize: 12,
                            color: _localPermGranted ? cs.primary : cs.error,
                          ),
                        ),
                        value: _localNotifyEnabled,
                        onChanged: (v) async {
                          await NotificationService.instance.setEnabled(v);
                          if (v) {
                            final ok = await NotificationService.instance.requestPermission();
                            if (mounted) setState(() => _localPermGranted = ok);
                          }
                          if (mounted) setState(() => _localNotifyEnabled = v);
                        },
                      ),
                      const SizedBox(height: 6),
                      DropdownButtonFormField<String>(
                        key: ValueKey('local_sound_$_localSound'),
                        initialValue: _localSound,
                        decoration: const InputDecoration(
                          labelText: '本机通知铃声',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'calypso', child: Text('Calypso（内置轻快铃声）')),
                          DropdownMenuItem(value: 'default', child: Text('系统默认提示音')),
                        ],
                        onChanged: (v) async {
                          if (v == null) return;
                          setState(() => _localSound = v);
                          await NotificationService.instance.setLocalSound(v);
                        },
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          if (!_localPermGranted) ...[
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () async {
                                  final messenger = ScaffoldMessenger.of(context);
                                  final ok = await NotificationService.instance.requestPermission();
                                  if (!mounted) return;
                                  setState(() => _localPermGranted = ok);
                                  messenger.showSnackBar(
                                    SnackBar(content: Text(ok ? '通知权限已授权' : '请在系统设置中开启通知权限')),
                                  );
                                },
                                child: const Text('申请权限'),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                final ok = await NotificationService.instance.showNotification(
                                  title: widget.activeProfile.botName,
                                  body: '本机通知测试成功 ✨',
                                  emitInAppBanner: true,
                                  ignoreEnabledToggle: true,
                                );
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  SnackBar(content: Text(ok ? '已发送本机通知' : '发送受限，请检查通知权限')),
                                );
                              },
                              child: const Text('本机测试'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.tonal(
                              onPressed: () => showProactivePushTestSheet(context, widget.gateway),
                              child: const Text('主动推送测试'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              // Card 2: Offline Push (Platform-tailored)
              _SettingsSectionHeader(
                _isIos && _iosKeepAlive ? '离线推送（Bark 已暂停 · 仅作备用）' : '离线锁屏推送',
              ),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: _isIos && _iosKeepAlive
                      ? Theme(
                          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: const EdgeInsets.only(top: 10),
                            title: const Text(
                              'Bark 备用通道（当前由软件自身推送）',
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                            ),
                            subtitle: Text(
                              '关闭上方「软件后台常驻推送」后将自动切回 Bark；点此可查看或修改配置',
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurface.withValues(alpha: 0.62),
                              ),
                            ),
                            children: [
                              _buildBarkFields(),
                              const SizedBox(height: 10),
                              _buildNtfyFields(),
                              const SizedBox(height: 10),
                              _buildWebhookField(),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('锁屏显示消息内容预览', style: TextStyle(fontSize: 14)),
                                value: _notifyPreview,
                                onChanged: (v) => setState(() => _notifyPreview = v),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: FilledButton(
                                      onPressed: _saving ? null : _save,
                                      child: Text(_saving ? '保存中…' : '保存推送配置'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  OutlinedButton(
                                    onPressed: _testRemotePush,
                                    child: const Text('测试 Bark'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _isIos
                                  ? '关闭后台常驻时，退出 App 或锁屏由云网关通过 Bark 推送到系统通知栏。'
                                  : '退出 App 或锁屏时由云网关通过 ntfy / Webhook 实时唤醒。',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: cs.onSurface.withValues(alpha: 0.65),
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (_isIos) _buildBarkFields() else _buildNtfyFields(),
                            const SizedBox(height: 6),
                            Theme(
                              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                              child: ExpansionTile(
                                tilePadding: EdgeInsets.zero,
                                childrenPadding: const EdgeInsets.only(top: 6, bottom: 6),
                                initiallyExpanded: _isIos ? hasOtherOnIos : hasOtherOnNonIos,
                                title: Text(
                                  _isIos ? '更多渠道（ntfy / Webhook）' : '更多渠道（iOS Bark / Webhook）',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: cs.onSurface.withValues(alpha: 0.72),
                                  ),
                                ),
                                children: [
                                  if (_isIos) _buildNtfyFields() else _buildBarkFields(),
                                  const SizedBox(height: 10),
                                  _buildWebhookField(),
                                ],
                              ),
                            ),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('锁屏显示消息内容预览', style: TextStyle(fontSize: 14)),
                              value: _notifyPreview,
                              onChanged: (v) => setState(() => _notifyPreview = v),
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: FilledButton(
                                    onPressed: _saving ? null : _save,
                                    child: Text(_saving ? '保存中…' : '保存推送配置'),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                OutlinedButton(
                                  onPressed: _testRemotePush,
                                  child: const Text('测试推送'),
                                ),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Sub-page 3: Theme Customization
// ============================================================================

class _ThemeSettingsPage extends StatelessWidget {
  const _ThemeSettingsPage({required this.themeCtrl});
  final YelingThemeController? themeCtrl;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('外观与主题')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: themeCtrl != null
                      ? ValueListenableBuilder<YelingThemeConfig>(
                          valueListenable: themeCtrl!,
                          builder: (context, cfg, _) => ThemeCustomizationCard(
                            config: cfg,
                            onChanged: (next) => themeCtrl!.updateTheme(next),
                          ),
                        )
                      : ThemeCustomizationCard(
                          config: const YelingThemeConfig(),
                          onChanged: (_) {},
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Sub-page 4: Custom Stickers Manager
// ============================================================================

class _StickersSettingsPage extends StatelessWidget {
  const _StickersSettingsPage({required this.gateway});
  final GatewayClient gateway;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 680;
    return Scaffold(
      appBar: AppBar(
        title: const Text('自定义表情包'),
        actions: [
          TextButton.icon(
            onPressed: () => pickAndAddCustomStickers(context, gateway),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('导入'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CustomStickerGrid(
              client: gateway,
              crossAxisCount: wide ? 7 : 5,
              padding: const EdgeInsets.all(12),
              onSelectSticker: (sticker) async {
                final messenger = ScaffoldMessenger.of(context);
                final action = await showDialog<String>(
                  context: context,
                  builder: (dlg) => AlertDialog(
                    title: Text(sticker.displayLabel),
                    content: const Text('要发送这张表情包到当前对话，还是移除？'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dlg, 'cancel'),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(dlg, 'delete'),
                        child: const Text('移除'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(dlg, 'send'),
                        child: const Text('发送'),
                      ),
                    ],
                  ),
                );
                if (action == 'delete') {
                  await gateway.removeCustomSticker(sticker);
                } else if (action == 'send') {
                  final ok = await gateway.sendCustomSticker(sticker);
                  if (!context.mounted) return;
                  messenger.showSnackBar(
                    SnackBar(content: Text(ok ? '已发送表情包' : '发送失败，请检查网络连接')),
                  );
                }
              },
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Sub-page 5: Server Profiles & Cross-Device Pairing
// ============================================================================

class _ConnectionSettingsPage extends StatefulWidget {
  const _ConnectionSettingsPage({
    required this.profiles,
    required this.activeProfile,
    required this.pairUri,
    required this.onSelectProfile,
    required this.onUpsertProfile,
    required this.onDeleteProfile,
  });

  final List<ServerProfile> profiles;
  final ServerProfile activeProfile;
  final String pairUri;
  final Future<void> Function(ServerProfile profile) onSelectProfile;
  final Future<void> Function(ServerProfile profile) onUpsertProfile;
  final Future<void> Function(String profileId) onDeleteProfile;

  @override
  State<_ConnectionSettingsPage> createState() => _ConnectionSettingsPageState();
}

class _ConnectionSettingsPageState extends State<_ConnectionSettingsPage> {
  late List<ServerProfile> _profiles;
  late ServerProfile _active;
  late String _pairUri;

  @override
  void initState() {
    super.initState();
    _profiles = List<ServerProfile>.of(widget.profiles);
    _active = widget.activeProfile;
    _pairUri = widget.pairUri;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('网关与跨设备配对'),
        actions: [
          TextButton.icon(
            onPressed: () {
              final nav = Navigator.of(context);
              nav.push(
                MaterialPageRoute(
                  builder: (_) => PairingScreen(
                    onSave: (p) async {
                      await widget.onUpsertProfile(p);
                      if (!mounted) return;
                      setState(() {
                        final idx = _profiles.indexWhere((x) => x.id == p.id);
                        if (idx >= 0) {
                          _profiles[idx] = p;
                        } else {
                          _profiles.add(p);
                        }
                        _active = p;
                        _pairUri = p.toPairingUri();
                      });
                      if (nav.mounted) nav.pop();
                    },
                  ),
                ),
              );
            },
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新增'),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              const _SettingsSectionHeader('已保存网关'),
              Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < _profiles.length; i++) ...[
                      Builder(
                        builder: (context) {
                          final prof = _profiles[i];
                          final selected = prof.id == _active.id;
                          return ListTile(
                            leading: Icon(
                              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                              color: selected ? cs.primary : null,
                            ),
                            title: Text('${prof.name} (${prof.botName})'),
                            subtitle: Text(
                              prof.isDemo
                                  ? '本地离线体验模式'
                                  : (prof.cleanRoomId == 'default'
                                      ? prof.httpBaseUrl
                                      : '${prof.httpBaseUrl} · room=${prof.cleanRoomId}'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () async {
                              await widget.onSelectProfile(prof);
                              if (!mounted) return;
                              setState(() {
                                _active = prof;
                                _pairUri = prof.toPairingUri();
                              });
                            },
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!prof.isDemo)
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined, size: 20),
                                    onPressed: () {
                                      final nav = Navigator.of(context);
                                      nav.push(
                                        MaterialPageRoute(
                                          builder: (_) => PairingScreen(
                                            initialProfile: prof,
                                            onSave: (p) async {
                                              await widget.onUpsertProfile(p);
                                              if (!mounted) return;
                                              setState(() {
                                                final idx = _profiles.indexWhere((x) => x.id == p.id);
                                                if (idx >= 0) _profiles[idx] = p;
                                                if (_active.id == p.id) {
                                                  _active = p;
                                                  _pairUri = p.toPairingUri();
                                                }
                                              });
                                              if (nav.mounted) nav.pop();
                                            },
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                if (_profiles.length > 1 || prof.isDemo)
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline, size: 20),
                                    onPressed: () async {
                                      final nav = Navigator.of(context);
                                      final deletingOnly = _profiles.length <= 1;
                                      await widget.onDeleteProfile(prof.id);
                                      if (!mounted) return;
                                      if (deletingOnly) {
                                        if (nav.mounted) nav.pop(true);
                                        return;
                                      }
                                      setState(() {
                                        _profiles.removeWhere((x) => x.id == prof.id);
                                        if (_active.id == prof.id && _profiles.isNotEmpty) {
                                          _active = _profiles.first;
                                          _pairUri = _active.toPairingUri();
                                        }
                                      });
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                      if (i < _profiles.length - 1)
                        Divider(
                          height: 1,
                          thickness: 0.6,
                          indent: 54,
                          color: Theme.of(context).dividerColor.withValues(alpha: 0.22),
                        ),
                    ],
                  ],
                ),
              ),

              if (!_active.isDemo) ...[
                const _SettingsSectionHeader('跨设备一键配对'),
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: QrImageView(
                            data: _pairUri,
                            version: QrVersions.auto,
                            size: 176,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () async {
                                  final messenger = ScaffoldMessenger.of(context);
                                  await Clipboard.setData(ClipboardData(text: _pairUri));
                                  if (!mounted) return;
                                  messenger.showSnackBar(
                                    const SnackBar(content: Text('已复制配对串（含网关密钥，请妥善保管）')),
                                  );
                                },
                                icon: const Icon(Icons.copy, size: 17),
                                label: const Text('复制配对串'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () async {
                                  final messenger = ScaffoldMessenger.of(context);
                                  await Clipboard.setData(
                                    ClipboardData(text: _active.healthWebhookUrl),
                                  );
                                  if (!mounted) return;
                                  messenger.showSnackBar(
                                    const SnackBar(content: Text('已复制健康 Webhook')),
                                  );
                                },
                                icon: const Icon(Icons.monitor_heart_outlined, size: 17),
                                label: const Text('健康接口'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
