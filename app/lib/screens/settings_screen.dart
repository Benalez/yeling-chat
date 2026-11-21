import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/server_profile.dart';
import '../services/gateway_client.dart';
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
    return Scaffold(
      appBar: AppBar(title: const Text('连接、朋友共享与推送设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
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
    );
  }
}
