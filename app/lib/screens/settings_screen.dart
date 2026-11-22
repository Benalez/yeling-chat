import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/server_profile.dart';
import '../models/theme_config.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';
import '../widgets/custom_sticker_sheet.dart';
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

  @override
  void initState() {
    super.initState();
    _pairUri = widget.activeProfile.toPairingUri();
    _loadServerPairUri();
  }

  Future<void> _loadServerPairUri() async {
    final res = await widget.gateway.fetchPairing();
    if (!mounted) return;
    final uri = res?['uri']?.toString() ?? '';
    if (uri.isNotEmpty) {
      setState(() => _pairUri = uri);
    }
  }

  Future<void> _testPush() async {
    final res = await widget.gateway.testPush();
    if (!mounted) return;
    final ok = res['ok'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '已触发测试通知，请留意手机锁屏弹窗' : '未配置推送：${res['detail'] ?? ''}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.activeProfile;
    final themeCtrl = YelingThemeScope.maybeOf(context);
    return Scaffold(
      appBar: AppBar(title: const Text('连接、朋友共享与外观设置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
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
                        '已添加 $count 个自定义表情包（支持跨端同步与长按聊天图片收藏）',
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
          ListenableBuilder(
            listenable: widget.gateway,
            builder: (context, _) {
              final hasCustomAvatar = widget.gateway.botAvatarBytes != null;
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('形象与头像', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          GestureDetector(
                            onTap: () => showBotAvatarSheet(context, widget.gateway, active.botName),
                            child: YelingAvatar(
                              avatarBytes: widget.gateway.botAvatarBytes,
                              fallbackText: active.botName,
                              radius: 28,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(active.botName, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 2),
                                Text(
                                  hasCustomAvatar ? '已启用自定义头像（网关同步保存）' : '默认文字头像，点击右侧从相册上传',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.68),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: () => pickAndUploadBotAvatar(context, widget.gateway),
                              icon: const Icon(Icons.photo_library_outlined),
                              label: const Text('更换夜绫头像'),
                            ),
                          ),
                          if (hasCustomAvatar) ...[
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              onPressed: () => resetBotAvatar(context, widget.gateway),
                              icon: const Icon(Icons.restart_alt),
                              label: const Text('恢复默认'),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 14),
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
                      title: Text(prof.name),
                      subtitle: Text(prof.httpBaseUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => widget.onSelectProfile(prof),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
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
                          if (widget.profiles.length > 1)
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: () => widget.onDeleteProfile(prof.id),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('扫码或复制配对串（给朋友快速配置）', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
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
                      size: 190,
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
                      label: const Text('复制一键配对串 (yeling://pair)'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('离线锁屏推送 & 缓存', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  const Text(
                    '• iPhone：安装 Bark，把 Bark URL 填到电脑 gateway_config.json 的 push.bark_url。\n'
                    '• 安卓：安装 ntfy，订阅私密 Topic 后填入 push.ntfy_topic。',
                    style: TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _testPush,
                          icon: const Icon(Icons.notifications_active_outlined),
                          label: const Text('测锁屏推送'),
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
                          icon: const Icon(Icons.cleaning_services_outlined),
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
