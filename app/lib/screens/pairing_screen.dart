import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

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
  final _pinCtrl = TextEditingController();

  bool _testing = false;
  bool _saving = false;
  GatewayCheckResult? _probe;

  @override
  void initState() {
    super.initState();
    final init = widget.initialProfile;
    if (init != null) {
      _nameCtrl.text = init.name;
      _httpCtrl.text = init.httpBaseUrl;
      _tokenCtrl.text = init.accessToken;
      _pinCtrl.text = init.tlsSha256;
    } else {
      _nameCtrl.text = '夜绫 (SakuraFrp / 局域网)';
      _httpCtrl.text = 'https://';
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _httpCtrl.dispose();
    _tokenCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  void _applyRawPairing(String raw) {
    final parsed = ServerProfile.tryParsePairing(raw);
    if (parsed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未识别到有效的 yeling://pair 配对串或 JSON')),
      );
      return;
    }
    setState(() {
      _nameCtrl.text = parsed.name;
      _httpCtrl.text = parsed.httpBaseUrl;
      _tokenCtrl.text = parsed.accessToken;
      _pinCtrl.text = parsed.tlsSha256;
      _probe = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已自动填入网关地址、密钥与 TLS 指纹')),
    );
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('剪贴板为空，请先复制网关打印的 Pair URI')),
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
      final curName = _nameCtrl.text.trim();
      if (curName.isEmpty || curName.contains('SakuraFrp')) {
        _nameCtrl.text = '本机网关测试';
      }
      _probe = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已切换为本机测试地址 https://127.0.0.1:8765（可配合同一套 Token/指纹）')),
    );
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
    final http = _httpCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    final existing = widget.initialProfile;
    return ServerProfile(
      id: existing?.id ?? 'prof_${DateTime.now().millisecondsSinceEpoch}',
      name: _nameCtrl.text.trim().isEmpty ? '夜绫' : _nameCtrl.text.trim(),
      httpBaseUrl: http,
      wsUrl: deriveWsUrl(http),
      accessToken: _tokenCtrl.text.trim(),
      tlsSha256: formatTlsPin(_pinCtrl.text),
      botName: _probe?.botName.isNotEmpty == true ? _probe!.botName : (existing?.botName ?? '夜绫'),
      botUin: existing?.botUin ?? '100000001',
      userName: existing?.userName ?? '主人',
      userUin: existing?.userUin ?? '200000001',
      lastReadSeqId: existing?.lastReadSeqId ?? 0,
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
        if (res.ok && _pinCtrl.text.trim().isEmpty && res.tlsSha256.isNotEmpty) {
          _pinCtrl.text = formatTlsPin(res.tlsSha256);
        }
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    final draft = _buildDraft();
    if (draft.httpBaseUrl.isEmpty || draft.accessToken.isEmpty) {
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.initialProfile == null ? '配置网关连接' : '编辑连接档案')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '朋友 / 换机 / 电脑端一键配置',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '直接粘贴电脑网关终端打印的 yeling://pair?... 配对串，或扫码导入，无需手敲指纹和 Token。',
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface.withOpacity(0.75),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _pasteFromClipboard,
                              icon: const Icon(Icons.content_paste),
                              label: const Text('一键粘贴配对串'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _supportsCameraScanner
                                ? OutlinedButton.icon(
                                    onPressed: _scanQr,
                                    icon: const Icon(Icons.qr_code_scanner),
                                    label: const Text('扫码导入'),
                                  )
                                : OutlinedButton.icon(
                                    onPressed: _fillLocalGatewayUrl,
                                    icon: const Icon(Icons.computer),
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
              labelText: '配置名称（如：家里局域网 / 学校 SakuraFrp）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _httpCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '网关 HTTPS 地址',
              hintText: 'https://hk-node.natfrp.cloud:23456',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _tokenCtrl,
            decoration: const InputDecoration(
              labelText: 'Access Token',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pinCtrl,
            decoration: const InputDecoration(
              labelText: '自签 TLS SHA-256 指纹（本地自签 HTTPS 必填，可自动填入）',
              hintText: '93:30:8E:6B:...',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          if (_probe != null) ...[
            Card(
              color: _probe!.ok ? Colors.green.withOpacity(0.14) : Colors.red.withOpacity(0.14),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _probe!.ok ? '✅ 网关连通成功 (${_probe!.botName})' : '❌ 连接失败：${_probe!.error}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    if (_probe!.ok) ...[
                      const SizedBox(height: 4),
                      Text('AstrBot OneBot 状态：${_probe!.onebotConnected ? "已连线" : "未连线（请确认电脑 AstrBot 已启动）"}'),
                      Text('离线锁屏推送：${_probe!.pushConfigured ? "已配置 Bark/ntfy" : "未配置（可在 gateway_config.json 添加）"}'),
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
                  style: FilledButton.styleFrom(backgroundColor: YelingTheme.crimson),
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
      appBar: AppBar(title: const Text('扫描网关配对二维码')),
      body: MobileScanner(
        onDetect: (capture) {
          if (_handled) return;
          for (final barcode in capture.barcodes) {
            final val = barcode.rawValue;
            if (val != null && (val.startsWith('yeling://') || val.trim().startsWith('{'))) {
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
