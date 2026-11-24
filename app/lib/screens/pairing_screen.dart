import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../models/quick_action.dart';
import '../models/server_profile.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';

class PairingScreen extends StatefulWidget {
  const PairingScreen({
    super.key,
    this.initialProfile,
    required this.onSave,
  });

  final ServerProfile? initialProfile;
  final Future<void> Function(ServerProfile profile) onSave;

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _nameCtrl = TextEditingController();
  final _httpCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  final _roomCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  bool _testing = false;
  bool _saving = false;
  bool _obscureToken = true;
  bool _showAdvanced = false;
  GatewayCheckResult? _probe;

  @override
  void initState() {
    super.initState();
    final init = widget.initialProfile;
    if (init != null) {
      _nameCtrl.text = init.name;
      _httpCtrl.text = init.httpBaseUrl;
      _tokenCtrl.text = init.accessToken;
      _roomCtrl.text = init.cleanRoomId == 'default' ? '' : init.cleanRoomId;
      _pinCtrl.text = init.tlsSha256;
      _showAdvanced = init.tlsSha256.isNotEmpty || init.cleanRoomId != 'default';
    } else {
      _httpCtrl.text = 'https://';
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _httpCtrl.dispose();
    _tokenCtrl.dispose();
    _roomCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  void _applyRawPairing(String raw) {
    final parsed = ServerProfile.tryParsePairing(raw);
    if (parsed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未识别到有效的 astrchat:// 或 yeling:// 配对串 / JSON')),
      );
      return;
    }
    setState(() {
      _nameCtrl.text = parsed.name;
      _httpCtrl.text = parsed.httpBaseUrl;
      _tokenCtrl.text = parsed.accessToken;
      _roomCtrl.text = parsed.cleanRoomId == 'default' ? '' : parsed.cleanRoomId;
      _pinCtrl.text = parsed.tlsSha256;
      _showAdvanced = parsed.tlsSha256.isNotEmpty || parsed.cleanRoomId != 'default';
      _probe = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已自动填入网关地址与密钥，可点击「测试连接」验证')),
    );
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('剪贴板为空，请先复制配对串或 JSON')),
      );
      return;
    }
    _applyRawPairing(text);
  }

  bool get _supportsCameraScanner =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  void _fillLocalGatewayUrl() {
    setState(() {
      _httpCtrl.text = 'https://127.0.0.1:8765';
      if (_nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = '本机网关';
      }
      _showAdvanced = true;
      _probe = null;
    });
  }

  Future<void> _scanQr() async {
    if (!_supportsCameraScanner) return;
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const _QrScannerPage()),
    );
    if (raw != null && raw.isNotEmpty && mounted) {
      _applyRawPairing(raw);
    }
  }

  ServerProfile _buildDraft() {
    var http = _httpCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    if (http.isNotEmpty && !http.startsWith('http://') && !http.startsWith('https://')) {
      http = 'https://$http';
    }
    final existing = widget.initialProfile;
    final resolvedBotName = _probe?.botName.isNotEmpty == true
        ? _probe!.botName
        : (existing?.botName ?? (_nameCtrl.text.trim().isNotEmpty ? _nameCtrl.text.trim() : 'AI 伙伴'));
    final resolvedUserName = _probe?.userName.isNotEmpty == true
        ? _probe!.userName
        : (existing?.userName ?? '我');
    final resolvedName = _nameCtrl.text.trim().isNotEmpty ? _nameCtrl.text.trim() : resolvedBotName;
    final resolvedRoom = _roomCtrl.text.trim().isEmpty ? 'default' : _roomCtrl.text.trim();
    final resolvedActions = _probe != null && _probe!.quickActions.isNotEmpty
        ? _probe!.quickActions
        : (existing?.quickActions ?? QuickAction.defaults);

    return ServerProfile(
      id: existing?.id ?? 'prof_${DateTime.now().millisecondsSinceEpoch}',
      name: resolvedName,
      httpBaseUrl: http,
      wsUrl: deriveWsUrl(http),
      accessToken: _tokenCtrl.text.trim(),
      tlsSha256: formatTlsPin(_pinCtrl.text),
      roomId: resolvedRoom,
      botName: resolvedBotName,
      botUin: existing?.botUin ?? '100000001',
      userName: resolvedUserName,
      userUin: existing?.userUin ?? '200000001',
      lastReadSeqId: existing?.lastReadSeqId ?? 0,
      quickActions: resolvedActions,
    );
  }

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _probe = null;
    });
    try {
      final res = await GatewayClient.probeProfile(_buildDraft());
      if (!mounted) return;
      setState(() {
        _probe = res;
        if (res.ok) {
          if (_nameCtrl.text.trim().isEmpty && res.botName.isNotEmpty) {
            _nameCtrl.text = res.botName;
          }
          if (_pinCtrl.text.trim().isEmpty && res.tlsSha256.isNotEmpty) {
            _pinCtrl.text = formatTlsPin(res.tlsSha256);
          }
        }
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    final draft = _buildDraft();
    if (draft.httpBaseUrl.isEmpty ||
        draft.httpBaseUrl == 'https://' ||
        draft.accessToken.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写网关地址与 Access Token')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(draft);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _modeLabel(String mode) {
    if (mode == 'cloudflare-worker') return 'Cloudflare Workers 云网关';
    if (mode == 'self-hosted-python') return '本地 Python 自托管网关';
    return '兼容网关';
  }

  @override
  Widget build(BuildContext context) {
    final palette = YelingPaletteExtension.of(context);
    final isNew = widget.initialProfile == null;
    return Scaffold(
      appBar: AppBar(title: Text(isNew ? '连接 AI 伙伴网关' : '编辑连接档案')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: palette.accent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(Icons.hub_outlined, color: palette.accent),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'AstrChat · 通用自托管框架',
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  '支持 Cloudflare Workers 云端网关与本地自建网关，一键扫码即可接入。',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _pasteFromClipboard,
                              icon: const Icon(Icons.content_paste, size: 18),
                              label: const Text('粘贴配对串'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _supportsCameraScanner
                                ? OutlinedButton.icon(
                                    onPressed: _scanQr,
                                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                                    label: const Text('扫码导入'),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: _fillLocalGatewayUrl,
                                    icon: const Icon(Icons.computer, size: 18),
                                    label: const Text('填本机测试地址'),
                                  ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '连接档案名称（可选，默认自动拉取伙伴名）',
                  hintText: '例如：我的云端伙伴 / 家里电脑',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _httpCtrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '网关 HTTPS 地址',
                  hintText: 'https://chat.yourdomain.com',
                  helperText: 'Cloudflare 自定义域名直接填 https://你的域名（无需端口和证书指纹）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _tokenCtrl,
                obscureText: _obscureToken,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Access Token',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(_obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => setState(() => _obscureToken = !_obscureToken),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  child: Row(
                    children: [
                      Icon(
                        _showAdvanced ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '高级选项（多房间 Room ID / 本地自签证书指纹）',
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.75),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_showAdvanced) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _roomCtrl,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '房间标识 Room ID（可选，默认 default）',
                    hintText: '留空即默认房间，多角色隔离可填英文标识',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pinCtrl,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '自签 TLS SHA-256 指纹（Cloudflare 请留空）',
                    hintText: '仅使用本地自签证书时填写',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (_probe != null) ...[
                Card(
                  color: _probe!.ok
                      ? Colors.green.withValues(alpha: 0.12)
                      : Colors.red.withValues(alpha: 0.12),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _probe!.ok
                              ? '连通成功：${_probe!.botName}（${_modeLabel(_probe!.gatewayMode)}）'
                              : '连接失败：${_probe!.error}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        if (_probe!.ok) ...[
                          const SizedBox(height: 4),
                          Text(
                            'AstrBot 状态：${_probe!.onebotConnected ? "已在线" : "未连线（请确认家里 AstrBot 与 Bridge 已运行）"}',
                          ),
                          Text(
                            '离线锁屏推送：${_probe!.pushConfigured ? "已配置 Bark / ntfy" : "尚未配置（进入 App 设置即可填写）"}',
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _testing ? null : _testConnection,
                      icon: _testing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.network_check),
                      label: const Text('测试连接'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: palette.accent),
                      onPressed: _saving ? null : _save,
                      icon: const Icon(Icons.check),
                      label: const Text('保存并进入聊天'),
                    ),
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

class _QrScannerPage extends StatefulWidget {
  const _QrScannerPage();

  @override
  State<_QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<_QrScannerPage> {
  bool _handled = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('扫描配对二维码')),
      body: MobileScanner(
        onDetect: (capture) {
          if (_handled) return;
          for (final barcode in capture.barcodes) {
            final val = barcode.rawValue;
            if (val != null && ServerProfile.looksLikePairingInput(val)) {
              _handled = true;
              Navigator.of(context).pop(val);
              break;
            }
          }
        },
      ),
    );
  }
}
