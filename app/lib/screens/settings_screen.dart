import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/push_settings.dart';
import '../models/server_profile.dart';
import '../models/theme_config.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';
import '../widgets/custom_sticker_sheet.dart';
import '../widgets/quick_actions_sheet.dart';
import '../widgets/theme_customization_card.dart';
import '../widgets/yeling_avatar.dart';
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
  String _pairUri = '';
  bool _loadingPush = true;
  bool _savingPush = false;
  bool _savingIdentity = false;
  Map<String, dynamic>? _latestHealth;

  late final TextEditingController _botNameCtrl;
  late final TextEditingController _userNameCtrl;

  final _barkUrlCtrl = TextEditingController();
  final _barkGroupCtrl = TextEditingController();
  final _ntfyUrlCtrl = TextEditingController();
  final _ntfyTopicCtrl = TextEditingController();
  String _barkSound = 'minuet';
  bool _notifyPreview = true;
  double _offlineGraceSec = 1.5;

  @override
  void initState() {
    super.initState();
    _pairUri = widget.activeProfile.toPairingUri();
    _botNameCtrl = TextEditingController(text: widget.activeProfile.botName);
    _userNameCtrl = TextEditingController(text: widget.activeProfile.userName);
    _loadRemoteSettings();
  }

  @override
  void dispose() {
    _botNameCtrl.dispose();
    _userNameCtrl.dispose();
    _barkUrlCtrl.dispose();
    _barkGroupCtrl.dispose();
    _ntfyUrlCtrl.dispose();
    _ntfyTopicCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRemoteSettings() async {
    final pairFuture = widget.gateway.fetchPairing();
    final pushFuture = widget.gateway.fetchPushSettings();
    final healthFuture = widget.gateway.fetchLatestHealth();

    final pairRes = await pairFuture;
    final pushCfg = await pushFuture;
    final healthRes = await healthFuture;
    if (!mounted) return;

    setState(() {
      final serverUri = (pairRes?['astrchat_uri'] ?? pairRes?['uri'] ?? '').toString();
      if (serverUri.isNotEmpty) {
        _pairUri = serverUri;
      }
      if (pushCfg != null) {
        _barkUrlCtrl.text = pushCfg.barkUrl;
        _barkGroupCtrl.text = pushCfg.barkGroup;
        _barkSound = PushSettings.barkSoundPresets.contains(pushCfg.barkSound)
            ? pushCfg.barkSound
            : 'minuet';
        _ntfyUrlCtrl.text = pushCfg.ntfyUrl;
        _ntfyTopicCtrl.text = pushCfg.ntfyTopic;
        _notifyPreview = pushCfg.notifyPreview;
        _offlineGraceSec = pushCfg.offlineGraceSeconds;
      }
      _latestHealth = healthRes;
      _loadingPush = false;
    });
  }

  Future<void> _saveIdentity() async {
    final bot = _botNameCtrl.text.trim();
    final user = _userNameCtrl.text.trim();
    if (bot.isEmpty || user.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('伙伴昵称和我的昵称均不能为空')),
      );
      return;
    }
    setState(() => _savingIdentity = true);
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
                ? '已在本地体验模式保存昵称'
                : (remote != null ? '已保存并同步到云端网关' : '已在本地保存（网关暂未连通）'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _savingIdentity = false);
    }
  }

  Future<void> _savePushSettings() async {
    setState(() => _savingPush = true);
    try {
      final settings = PushSettings(
        barkUrl: _barkUrlCtrl.text.trim(),
        barkSound: _barkSound,
        barkGroup: _barkGroupCtrl.text.trim().isEmpty ? 'astrchat' : _barkGroupCtrl.text.trim(),
        appUrlScheme: 'astrchat://open',
        ntfyUrl: _ntfyUrlCtrl.text.trim(),
        ntfyTopic: _ntfyTopicCtrl.text.trim(),
        offlineGraceSeconds: _offlineGraceSec,
        notifyPreview: _notifyPreview,
      );
      final ok = await widget.gateway.updatePushSettings(settings);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.activeProfile.isDemo
                ? '已在本地体验模式暂存推送参数'
                : (ok ? '推送配置已同步到网关' : '保存失败，请检查网关版本或网络连接'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _savingPush = false);
    }
  }

  Future<void> _testPush() async {
    final res = await widget.gateway.testPush();
    if (!mounted) return;
    final ok = res['ok'] == true;
    final isDemo = res['demo'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isDemo
              ? '本地体验模式：已模拟触发推送通知（绑定真实网关后会发往手机锁屏）'
              : (ok ? '已触发测试通知，请留意锁屏弹窗' : '未配置推送：${res['detail'] ?? ''}'),
        ),
      ),
    );
  }

  Future<void> _editQuickActions() async {
    final updated = await showQuickActionsEditorSheet(
      context,
      initialActions: widget.activeProfile.quickActions,
    );
    if (updated == null || !mounted) return;
    await widget.onUpsertProfile(widget.activeProfile.copyWith(quickActions: updated));
    await widget.gateway.updateRemoteProfile(quickActions: updated);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('快捷指令已保存并同步')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.activeProfile;
    final themeCtrl = YelingThemeScope.maybeOf(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设置与云端配置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (active.isDemo) ...[
                Card(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.45),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.science_outlined, color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 8),
                            const Text(
                              '当前处于本地体验模式',
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '所有主题、头像、快捷指令与聊天记录均可自由体验并保存在本机，不会联网发送数据。',
                          style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.78),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () {
                                final nav = Navigator.of(context);
                                nav.push(
                                  MaterialPageRoute(
                                    builder: (_) => PairingScreen(
                                      onSave: (p) async {
                                        await widget.onUpsertProfile(p);
                                        if (nav.mounted) {
                                          nav.popUntil((route) => route.isFirst);
                                        }
                                      },
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.link, size: 18),
                              label: const Text('连接真实网关'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await widget.gateway.resetDemoConversation();
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('已重置本地演示对话')),
                                );
                              },
                              icon: const Icon(Icons.refresh, size: 18),
                              label: const Text('重置演示对话'),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                final nav = Navigator.of(context);
                                await widget.onDeleteProfile(active.id);
                                if (nav.mounted) nav.pop();
                              },
                              icon: const Icon(Icons.logout, size: 18),
                              label: const Text('退出体验模式'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              // 1. Partner & User Identity + Avatars
              ListenableBuilder(
                listenable: widget.gateway,
                builder: (context, _) {
                  final hasBotAv = widget.gateway.botAvatarBytes != null;
                  final hasUserAv = widget.gateway.userAvatarBytes != null;
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('伙伴与个人形象', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              GestureDetector(
                                onTap: () => showRoleAvatarSheet(context, widget.gateway, active.botName, role: 'bot'),
                                child: YelingAvatar(
                                  avatarBytes: widget.gateway.botAvatarBytes,
                                  fallbackText: active.botName,
                                  radius: 26,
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
                              const SizedBox(width: 6),
                              IconButton(
                                tooltip: '更换伙伴头像',
                                onPressed: () => pickAndUploadAvatar(context, widget.gateway, role: 'bot'),
                                icon: const Icon(Icons.photo_library_outlined),
                              ),
                              if (hasBotAv)
                                IconButton(
                                  tooltip: '恢复默认头像',
                                  onPressed: () => resetRoleAvatar(context, widget.gateway, role: 'bot'),
                                  icon: const Icon(Icons.restart_alt),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              GestureDetector(
                                onTap: () => showRoleAvatarSheet(context, widget.gateway, active.userName, role: 'user'),
                                child: YelingAvatar(
                                  avatarBytes: widget.gateway.userAvatarBytes,
                                  fallbackText: active.userName,
                                  radius: 26,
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
                              const SizedBox(width: 6),
                              IconButton(
                                tooltip: '更换我的头像',
                                onPressed: () => pickAndUploadAvatar(context, widget.gateway, role: 'user'),
                                icon: const Icon(Icons.photo_library_outlined),
                              ),
                              if (hasUserAv)
                                IconButton(
                                  tooltip: '恢复默认头像',
                                  onPressed: () => resetRoleAvatar(context, widget.gateway, role: 'user'),
                                  icon: const Icon(Icons.restart_alt),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.tonalIcon(
                              onPressed: _savingIdentity ? null : _saveIdentity,
                              icon: const Icon(Icons.sync),
                              label: Text(
                                _savingIdentity
                                    ? '正在保存…'
                                    : (active.isDemo ? '保存本地昵称' : '保存昵称并同步到网关'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),

              // 2. Push Notifications (Bark / ntfy) editable right inside iOS App!
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text('iOS 锁屏推送 (Bark / ntfy)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          const Spacer(),
                          if (_loadingPush)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '每个用户填入自己的 Bark URL（如 https://api.day.app/你的Key），即可在 App 后台接收合并推送。',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _barkUrlCtrl,
                        autocorrect: false,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'Bark 推送地址 (iOS 推荐)',
                          hintText: 'https://api.day.app/YourDeviceKey',
                          isDense: true,
                          border: OutlineInputBorder(),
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
                                labelText: 'Bark 提示音',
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
                                labelText: '推送分组',
                                hintText: 'astrchat',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _ntfyUrlCtrl,
                              autocorrect: false,
                              decoration: const InputDecoration(
                                labelText: 'ntfy 服务地址 (可选)',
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
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('锁屏显示消息内容预览', style: TextStyle(fontSize: 14)),
                        value: _notifyPreview,
                        onChanged: (v) => setState(() => _notifyPreview = v),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _savingPush ? null : _savePushSettings,
                              icon: const Icon(Icons.save_outlined, size: 18),
                              label: Text(_savingPush ? '保存中…' : '保存推送配置'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: _testPush,
                            icon: const Icon(Icons.notifications_active_outlined, size: 18),
                            label: const Text('测试推送'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // 3. Configurable Quick Actions
              Card(
                child: ListTile(
                  leading: const Icon(Icons.bolt_outlined),
                  title: const Text('快捷指令面板', style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('当前已配置 ${active.quickActions.length} 个快捷按钮（如 /语音 状态、/课表 今天 等）'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _editQuickActions,
                ),
              ),
              const SizedBox(height: 14),

              // 4. Theme customization
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('界面配色自定义', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 10),
                      if (themeCtrl != null)
                        ValueListenableBuilder<YelingThemeConfig>(
                          valueListenable: themeCtrl,
                          builder: (context, cfg, _) => ThemeCustomizationCard(
                            config: cfg,
                            onChanged: (next) => themeCtrl.updateTheme(next),
                          ),
                        )
                      else
                        ThemeCustomizationCard(
                          config: const YelingThemeConfig(),
                          onChanged: (_) {},
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // 5. Custom Stickers
              ListenableBuilder(
                listenable: widget.gateway,
                builder: (context, _) {
                  final count = widget.gateway.customStickers.length;
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('我的表情包管理', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text(
                            '已添加 $count 个自定义表情包（云端跨设备同步，聊天中长按图片也可一键收藏）',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.68),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () => pickAndAddCustomStickers(context, widget.gateway),
                                  icon: const Icon(Icons.add_photo_alternate_outlined),
                                  label: const Text('导入新表情包'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () {
                                    showModalBottomSheet<void>(
                                      context: context,
                                      isScrollControlled: true,
                                      builder: (ctx) => SafeArea(
                                        child: SizedBox(
                                          height: 360,
                                          child: Column(
                                            children: [
                                              Padding(
                                                padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                                                child: Row(
                                                  children: [
                                                    const Text(
                                                      '管理自定义表情包',
                                                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                                                    ),
                                                    const Spacer(),
                                                    IconButton(
                                                      icon: const Icon(Icons.close),
                                                      onPressed: () => Navigator.pop(ctx),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Expanded(
                                                child: CustomStickerGrid(
                                                  client: widget.gateway,
                                                  crossAxisCount: MediaQuery.sizeOf(ctx).width >= 680 ? 7 : 5,
                                                  onSelectSticker: (sticker) async {
                                                    final messenger = ScaffoldMessenger.of(context);
                                                    final action = await showDialog<String>(
                                                      context: ctx,
                                                      builder: (dlg) => AlertDialog(
                                                        title: Text(sticker.displayLabel),
                                                        content: const Text('要将这张表情包发送到当前对话，还是从列表移除？'),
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
                                                      await widget.gateway.removeCustomSticker(sticker);
                                                    } else if (action == 'send') {
                                                      if (ctx.mounted) Navigator.pop(ctx);
                                                      final ok = await widget.gateway.sendCustomSticker(sticker);
                                                      if (!mounted) return;
                                                      messenger.showSnackBar(
                                                        SnackBar(
                                                          content: Text(ok ? '已发送表情包' : '发送失败，请检查网络连接'),
                                                        ),
                                                      );
                                                    }
                                                  },
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(Icons.collections_outlined),
                                  label: const Text('查看 / 删除'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),

              // 6. Saved Server Profiles
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('已保存连接档案', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          TextButton.icon(
                            onPressed: () {
                              final nav = Navigator.of(context);
                              nav.push(
                                MaterialPageRoute(
                                  builder: (_) => PairingScreen(
                                    onSave: (p) async {
                                      await widget.onUpsertProfile(p);
                                      if (nav.mounted) nav.pop();
                                    },
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.add),
                            label: const Text('新增'),
                          ),
                        ],
                      ),
                      for (final prof in widget.profiles)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            prof.id == active.id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            color: prof.id == active.id ? Theme.of(context).colorScheme.primary : null,
                          ),
                          title: Text('${prof.name} (${prof.botName})'),
                          subtitle: Text(
                            prof.isDemo
                                ? '本地离线体验模式 · 无需网关'
                                : (prof.cleanRoomId == 'default'
                                    ? prof.httpBaseUrl
                                    : '${prof.httpBaseUrl} · room=${prof.cleanRoomId}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => widget.onSelectProfile(prof),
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
                                            if (nav.mounted) nav.pop();
                                          },
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              if (widget.profiles.length > 1 || prof.isDemo)
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 20),
                                  onPressed: () async {
                                    final nav = Navigator.of(context);
                                    final deletingOnly = widget.profiles.length <= 1;
                                    await widget.onDeleteProfile(prof.id);
                                    if (deletingOnly && nav.mounted) nav.pop();
                                  },
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // 7. Pairing QR Share (real gateway only)
              if (!active.isDemo) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text('跨设备配对二维码 / 配对串', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: QrImageView(
                            data: _pairUri,
                            version: QrVersions.auto,
                            size: 184,
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final messenger = ScaffoldMessenger.of(context);
                              await Clipboard.setData(ClipboardData(text: _pairUri));
                              if (!mounted) return;
                              messenger.showSnackBar(
                                const SnackBar(content: Text('已复制配对串，请妥善保管（内含网关密钥）')),
                              );
                            },
                            icon: const Icon(Icons.copy),
                            label: const Text('复制一键配对串 (astrchat://pair)'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // 8. Apple Watch Health Webhook & Local Cache
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Apple Watch 健康同步 & 缓存', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      if (_latestHealth != null)
                        Text(
                          '最近同步 (${_latestHealth!['recorded_at'] ?? ''})：'
                          '步数 ${_latestHealth!['steps'] ?? '-'} · '
                          '静息心率 ${_latestHealth!['resting_bpm'] ?? '-'} · '
                          '睡眠 ${_latestHealth!['sleep_hours'] ?? '-'}h',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.78),
                          ),
                        )
                      else
                        Text(
                          '支持 iOS 快捷指令或 Health Export 直推健康数据到云网关，再自动同步给家里 AstrBot 插件。',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                          ),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: active.isDemo
                                  ? () {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(
                                          content: Text('请先绑定真实网关后再复制个人健康 Webhook'),
                                        ),
                                      );
                                    }
                                  : () async {
                                      final messenger = ScaffoldMessenger.of(context);
                                      await Clipboard.setData(ClipboardData(text: active.healthWebhookUrl));
                                      if (!mounted) return;
                                      messenger.showSnackBar(
                                        const SnackBar(content: Text('已复制个人健康 Webhook URL（含 Token）')),
                                      );
                                    },
                              icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                              label: const Text('复制健康 Webhook'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await widget.gateway.store.clearMediaCache(active.id);
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('已清理本地图片与语音缓存')),
                                );
                              },
                              icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                              label: const Text('清理媒体缓存'),
                            ),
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
