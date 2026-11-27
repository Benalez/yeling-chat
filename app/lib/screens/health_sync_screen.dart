import 'dart:io';

import 'package:astrchat_notifier/astrchat_notifier.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/server_profile.dart';
import '../services/gateway_client.dart';
import '../services/miband_health_parser.dart';
import '../services/xiaomi_health_service.dart';

/// Unified wearable health sync screen supporting:
/// - Android Xiaomi Smart Band (小米运动健康 Mi Fitness / Zepp Life / Gadgetbridge /
///   Notify for Xiaomi / MacroDroid / Health Connect / CSV-JSON-ZIP import / Phone Step Sensor)
/// - iOS Apple Watch (Health Export Webhook / iOS Shortcuts automation)
class HealthSyncScreen extends StatefulWidget {
  const HealthSyncScreen({
    super.key,
    required this.profile,
    required this.gateway,
    this.initialHealth,
  });

  final ServerProfile profile;
  final GatewayClient gateway;
  final Map<String, dynamic>? initialHealth;

  @override
  State<HealthSyncScreen> createState() => _HealthSyncScreenState();
}

class _HealthSyncScreenState extends State<HealthSyncScreen> {
  Map<String, dynamic>? _health;
  Map<String, dynamic> _androidEnv = const {'available': false};
  bool _loading = true;
  bool _uploading = false;
  bool _readingSteps = false;
  String? _lastImportNote;

  final _stepsCtrl = TextEditingController();
  final _hrCtrl = TextEditingController();
  final _rhrCtrl = TextEditingController();
  final _sleepCtrl = TextEditingController();
  final _spo2Ctrl = TextEditingController();
  final _stressCtrl = TextEditingController();
  final _kcalCtrl = TextEditingController();

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isIos => !kIsWeb && Platform.isIOS;

  @override
  void initState() {
    super.initState();
    _health = widget.initialHealth;
    XiaomiHealthService.instance.addListener(_onXiaomiChanged);
    XiaomiHealthService.instance.init();
    _refreshAll();
  }

  @override
  void dispose() {
    XiaomiHealthService.instance.removeListener(_onXiaomiChanged);
    _stepsCtrl.dispose();
    _hrCtrl.dispose();
    _rhrCtrl.dispose();
    _sleepCtrl.dispose();
    _spo2Ctrl.dispose();
    _stressCtrl.dispose();
    _kcalCtrl.dispose();
    super.dispose();
  }

  void _onXiaomiChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _refreshAll() async {
    setState(() => _loading = true);
    final hFuture = widget.gateway.fetchLatestHealth();
    final envFuture = _isAndroid
        ? AstrchatNotifier.getAndroidHealthEnv()
        : Future<Map<String, dynamic>>.value(const {'available': false});
    final h = await hFuture;
    final env = await envFuture;
    if (!mounted) return;
    setState(() {
      _health = h;
      _androidEnv = env;
      _loading = false;
    });
  }

  Future<void> _importMiBandFile() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['csv', 'json', 'zip', 'txt'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final item = picked.files.first;
      Uint8List? bytes = item.bytes;
      if ((bytes == null || bytes.isEmpty) && item.path != null && item.path!.isNotEmpty) {
        bytes = await File(item.path!).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('未能读取文件内容')));
        return;
      }

      final parsed = MiBandHealthParser.parseBytes(bytes, filename: item.name);
      if (parsed == null) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('未识别到有效的小米手环健康指标，请确认选择的是小米运动健康 / Zepp Life / Gadgetbridge 导出的 CSV / JSON / ZIP 文件'),
          ),
        );
        return;
      }

      setState(() => _uploading = true);
      final res = await widget.gateway.reportHealth(parsed.payload);
      if (!mounted) return;
      final ok = res['ok'] == true;
      final updatedHealth = res['health'] is Map<String, dynamic>
          ? res['health'] as Map<String, dynamic>
          : _health;
      setState(() {
        _uploading = false;
        if (ok && updatedHealth != null) {
          _health = updatedHealth;
        }
        _lastImportNote = ok
            ? '已导入「${parsed.detectedFormat}」：${parsed.summary}'
            : '上传失败：${res['detail'] ?? '请检查网关连接'}';
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? '小米手环数据已同步到网关并推送给 AI 伙伴（${parsed.summary}）'
                : '同步失败：${res['detail'] ?? '未知错误'}',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _uploading = false);
        messenger.showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  Future<void> _readAndroidSteps() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _readingSteps = true);
    try {
      final steps = await AstrchatNotifier.readAndroidStepCounter();
      if (!mounted) return;
      if (steps != null && steps > 0) {
        _stepsCtrl.text = '$steps';
        messenger.showSnackBar(
          SnackBar(content: Text('已读取手机计步器累计步数：$steps（可按需修改后上报）')),
        );
      } else {
        messenger.showSnackBar(
          const SnackBar(content: Text('未读取到传感器步数，请授予「健身运动」权限或手动填写')),
        );
      }
    } finally {
      if (mounted) setState(() => _readingSteps = false);
    }
  }

  Future<void> _submitManualHealth() async {
    final messenger = ScaffoldMessenger.of(context);
    final payload = <String, dynamic>{
      'source': _isAndroid ? 'mi_band_android' : (_isIos ? 'apple_watch_manual' : 'manual'),
    };
    void addNum(String key, String raw) {
      final t = raw.trim();
      if (t.isEmpty) return;
      final n = num.tryParse(t);
      if (n != null) payload[key] = n;
    }

    addNum('steps', _stepsCtrl.text);
    addNum('latest_bpm', _hrCtrl.text);
    addNum('resting_bpm', _rhrCtrl.text);
    addNum('sleep_hours', _sleepCtrl.text);
    addNum('blood_oxygen', _spo2Ctrl.text);
    addNum('stress', _stressCtrl.text);
    addNum('active_energy_kcal', _kcalCtrl.text);

    if (payload.length <= 1) {
      messenger.showSnackBar(const SnackBar(content: Text('请至少填写一项健康指标后再上报')));
      return;
    }

    setState(() => _uploading = true);
    try {
      final res = await widget.gateway.reportHealth(payload);
      if (!mounted) return;
      final ok = res['ok'] == true;
      if (ok && res['health'] is Map<String, dynamic>) {
        setState(() => _health = res['health'] as Map<String, dynamic>);
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            ok ? '健康数据已同步到网关（同日其他指标自动保留合并）' : '上报失败：${res['detail'] ?? '未知错误'}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _copyText(String text, String toast) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(toast)));
  }

  Widget _buildMetricTile(IconData icon, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: cs.primary),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(fontSize: 11, color: cs.onSurface.withValues(alpha: 0.65)),
              ),
              Text(
                value,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHealthSummaryCard() {
    final h = _health;
    final cs = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.monitor_heart_rounded, color: cs.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '当前云端健康状态',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  tooltip: '刷新健康数据',
                  onPressed: _loading ? null : _refreshAll,
                  icon: _loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
            if (h == null) ...[
              const SizedBox(height: 6),
              Text(
                '云端暂未收到健康数据。在下方任选小米手环 / Apple Watch 方式同步一次，数据就会自动推送给你的 AI 伙伴。',
                style: TextStyle(fontSize: 13, color: cs.onSurface.withValues(alpha: 0.72)),
              ),
            ] else ...[
              Text(
                '同步时间：${h['recorded_at'] ?? '-'} · 来源：${h['source'] ?? '-'}',
                style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.65)),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (h['steps'] != null)
                    _buildMetricTile(Icons.directions_walk, '步数', '${h['steps']} 步'),
                  if (h['sleep_hours'] != null)
                    _buildMetricTile(
                      Icons.bedtime_outlined,
                      '睡眠',
                      '${h['sleep_hours']} h'
                          '${h['sleep_deep_hours'] != null ? ' (深睡 ${h['sleep_deep_hours']}h)' : ''}',
                    ),
                  if (h['resting_bpm'] != null)
                    _buildMetricTile(Icons.favorite_outline, '静息心率', '${h['resting_bpm']} bpm'),
                  if (h['latest_bpm'] != null || h['heart_bpm'] != null)
                    _buildMetricTile(
                      Icons.timeline,
                      '心率',
                      '${h['latest_bpm'] ?? h['heart_bpm']} bpm',
                    ),
                  if (h['blood_oxygen'] != null)
                    _buildMetricTile(Icons.air, '血氧 SpO2', '${h['blood_oxygen']}%'),
                  if (h['stress'] != null)
                    _buildMetricTile(Icons.psychology_outlined, '手环压力', '${h['stress']}'),
                  if (h['active_energy_kcal'] != null)
                    _buildMetricTile(
                      Icons.local_fire_department_outlined,
                      '活动能量',
                      '${h['active_energy_kcal']} kcal',
                    ),
                  if (h['exercise_minutes'] != null)
                    _buildMetricTile(
                      Icons.fitness_center,
                      '锻炼时长',
                      '${h['exercise_minutes']} 分钟',
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildXiaomiBandCard() {
    final cs = Theme.of(context).colorScheme;
    final hasMiFitness = _androidEnv['miFitnessInstalled'] == true;
    final hasZepp = _androidEnv['zeppLifeInstalled'] == true;
    final hasHealthConnect = _androidEnv['healthConnectInstalled'] == true;
    final hasNotify = _androidEnv['notifyXiaomiInstalled'] == true;
    final hasGadgetbridge = _androidEnv['gadgetbridgeInstalled'] == true;
    final webhookUrl = widget.profile.healthWebhookUrl;
    final queryWebhookExample =
        '$webhookUrl&source=mi_band&steps=8500&latest_bpm=75&resting_bpm=62&sleep_hours=7.2&blood_oxygen=98&stress=35';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.watch_rounded, color: cs.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Android 小米手环健康接入',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_isAndroid)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '当前端推荐',
                      style: TextStyle(fontSize: 11, color: cs.onPrimaryContainer),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '支持小米手环 7/8/9/10（小米运动健康 Mi Fitness / Zepp Life / Notify for Xiaomi / Gadgetbridge / MacroDroid / Health Connect）。',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withValues(alpha: 0.72)),
            ),
            if (_isAndroid) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ActionChip(
                    avatar: Icon(
                      hasMiFitness ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 16,
                      color: hasMiFitness ? Colors.green : cs.outline,
                    ),
                    label: Text(hasMiFitness ? '小米运动健康 (点击打开)' : '未检测到小米运动健康'),
                    onPressed: hasMiFitness
                        ? () => AstrchatNotifier.openAndroidApp('com.mi.health')
                        : null,
                  ),
                  if (hasZepp)
                    ActionChip(
                      avatar: const Icon(Icons.check_circle, size: 16, color: Colors.green),
                      label: const Text('Zepp Life (打开)'),
                      onPressed: () => AstrchatNotifier.openAndroidApp('com.xiaomi.hm.health'),
                    ),
                  if (hasHealthConnect)
                    ActionChip(
                      avatar: const Icon(Icons.check_circle, size: 16, color: Colors.green),
                      label: const Text('Health Connect (设置)'),
                      onPressed: () => AstrchatNotifier.openAndroidApp('health_connect'),
                    ),
                  if (hasNotify)
                    const Chip(
                      avatar: Icon(Icons.check_circle, size: 16, color: Colors.green),
                      label: Text('Notify for Xiaomi'),
                    ),
                  if (hasGadgetbridge)
                    const Chip(
                      avatar: Icon(Icons.check_circle, size: 16, color: Colors.green),
                      label: Text('Gadgetbridge'),
                    ),
                ],
              ),
            ],
            const Divider(height: 22),

            // Method 1: File Import (Mi Fitness / Zepp Life / Gadgetbridge CSV/JSON/ZIP)
            const Text(
              '方式一：一键导入小米手环导出文件（零配置）',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '在「小米运动健康 → 我的 → 设置 → 隐私/数据导出」或 Zepp Life 导出健康包后，直接选择 .csv / .json / .zip 文件即可自动提取最新一天步数、睡眠分期、心率、血氧和压力值。',
              style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _uploading ? null : _importMiBandFile,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: Text(_uploading ? '正在解析并上传…' : '选择小米手环 CSV / JSON / ZIP 文件导入'),
              ),
            ),
            if (_lastImportNote != null) ...[
              const SizedBox(height: 6),
              Text(
                _lastImportNote!,
                style: TextStyle(fontSize: 12, color: cs.primary),
              ),
            ],

            const Divider(height: 22),

            // Method 2: Automated Real-time Webhook (Notify for Xiaomi / MacroDroid / Tasker / Health Connect Sync)
            const Text(
              '方式二：全自动后台实时推送（推荐长期使用）',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '配合 Notify for Xiaomi、MacroDroid、Tasker 或 Health Connect Webhook 同步工具，定时向网关 POST JSON（或直接带 URL 参数）即可自动实时更新，网关会自动镜像到电脑端 AstrBot 的 health.json。',
              style: TextStyle(fontSize: 12, color: cs.onSurface.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: widget.profile.isDemo
                      ? null
                      : () => _copyText(webhookUrl, '已复制小米手环 Webhook 地址（含 Token）'),
                  icon: const Icon(Icons.link, size: 17),
                  label: const Text('复制 Webhook 地址'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _copyText(
                    MiBandHealthParser.webhookPayloadTemplate,
                    '已复制小米手环标准 JSON 模板',
                  ),
                  icon: const Icon(Icons.data_object, size: 17),
                  label: const Text('复制 JSON 模板'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.profile.isDemo
                      ? null
                      : () => _copyText(
                            queryWebhookExample,
                            '已复制 URL 参数上报示例（适合 MacroDroid / Notify 直接 POST）',
                          ),
                  icon: const Icon(Icons.code, size: 17),
                  label: const Text('复制免 JSON 参数示例'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('查看小米手环 3 种全自动同步配置步骤', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '【方案 A：Notify for Xiaomi（最省心，支持小米手环直连）】\n'
                    '1. 安装 Notify for Xiaomi 并绑定你的小米手环。\n'
                    '2. 进入 设置 → 第三方同步 / Webhook → 开启自定义 HTTP POST。\n'
                    '3. 粘贴上面复制的 Webhook 地址，选择定时或每次同步步数/心率/睡眠时自动推送即可。\n\n'
                    '【方案 B：小米运动健康 + Health Connect + Webhook 同步工具】\n'
                    '1. 在「小米运动健康 → 我的 → 第三方数据」开启「Health Connect（健康连接）」同步。\n'
                    '2. 使用支持 Health Connect Webhook 的转发工具（如 Health Connect Sync / Tasker 插件）定时将今日数据 POST 到上面的 Webhook 地址。\n\n'
                    '【方案 C：MacroDroid / Tasker 定时推送（无需 Google 服务，国产系统通用）】\n'
                    '1. 新建定时触发器（如每 1~2 小时或打开 AstrChat 时）。\n'
                    '2. 动作选择「HTTP 请求 (POST)」，URL 填入上面复制的 Webhook 地址，Body 粘贴标准 JSON 模板并替换变量（支持中文键名如 步数/心率/睡眠/血氧/压力值）。',
                    style: TextStyle(fontSize: 12.2, height: 1.5, color: cs.onSurface.withValues(alpha: 0.78)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildManualAndSensorCard() {
    final hasSensor = _androidEnv['hasStepSensor'] == true;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '快速上报 / 手机步数读取',
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_isAndroid && hasSensor)
                  TextButton.icon(
                    onPressed: _readingSteps ? null : _readAndroidSteps,
                    icon: const Icon(Icons.directions_walk, size: 17),
                    label: Text(_readingSteps ? '读取中…' : '读取本机计步器'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              '只需填你想更新的几项，同日已同步的其他指标会自动保留合并。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _stepsCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '今日步数', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _sleepCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: '睡眠 (小时)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _hrCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '最新心率 (bpm)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _rhrCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '静息心率 (bpm)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _spo2Ctrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '血氧 (%)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _stressCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '压力值 (1-100)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _kcalCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '卡路里', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _uploading ? null : _submitManualHealth,
                icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                label: Text(_uploading ? '正在上报…' : '立即同步给 AI 伙伴'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAppleWatchCard() {
    final cs = Theme.of(context).colorScheme;
    final cleanEndpoint = '${widget.profile.httpBaseUrl}/api/v1/health/webhook';
    final bearerValue = 'Bearer ${widget.profile.accessToken}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.watch_later_outlined, color: cs.primary),
                const SizedBox(width: 8),
                const Text(
                  'iOS Apple Watch 健康接入',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '原生兼容 Health Export (ExportBundle 分阶段睡眠/心率/锻炼分钟)、Health Auto Export 及 iOS 快捷指令自动导出（已自动转换 UTC 到北京时间 +08:00）。',
              style: TextStyle(fontSize: 12.2, color: cs.onSurface.withValues(alpha: 0.72)),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: widget.profile.isDemo
                      ? null
                      : () => _copyText(widget.profile.healthWebhookUrl, '已复制免 Header 完整 Webhook 地址'),
                  icon: const Icon(Icons.link, size: 17),
                  label: const Text('复制含 Token 地址'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.profile.isDemo
                      ? null
                      : () => _copyText(cleanEndpoint, '已复制 Webhook URL（配合下方 Authorization Header 使用）'),
                  icon: const Icon(Icons.http, size: 17),
                  label: const Text('复制纯 URL'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.profile.isDemo
                      ? null
                      : () => _copyText(bearerValue, '已复制 Authorization 值（Header 名称请填 Authorization）'),
                  icon: const Icon(Icons.key_outlined, size: 17),
                  label: const Text('复制 Bearer 值'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _syncXiaomiCloudNow() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final snap = await XiaomiHealthService.instance.syncNow(
        pushToGateway: true,
        reportHealth: widget.gateway.reportHealth,
      );
      if (!mounted) return;
      final latest = await widget.gateway.fetchLatestHealth();
      if (!mounted) return;
      setState(() {
        if (latest != null) _health = latest;
      });
      final latestDay = snap?.latestDay;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            latestDay != null
                ? '已从小米运动健康云端同步 ${latestDay.day} 健康数据到网关'
                : '已连接小米云端，暂未查到近期运动健康汇总记录',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('小米云端同步失败：$e')));
    }
  }

  Widget _buildXiaomiCloudSyncCard() {
    final cs = Theme.of(context).colorScheme;
    final xm = XiaomiHealthService.instance;
    final state = xm.loginState;
    final session = xm.activeQrSession;
    final snap = xm.snapshot;
    final latestDay = snap?.latestDay;

    return Card(
      margin: EdgeInsets.zero,
      color: xm.isBound ? cs.primaryContainer.withValues(alpha: 0.24) : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.qr_code_scanner_rounded, color: cs.primary, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '小米运动健康云端直连（方式 A · Android / iOS 通用）',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    xm.isBound ? '已绑定' : '未绑定',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'App 内直接扫码绑定小米账号并从小米运动健康云端拉取每日步数、睡眠、心率、血氧，自动同步给 AI 伙伴（凭证仅保存在本机）。',
              style: TextStyle(fontSize: 12.5, color: cs.onSurface.withValues(alpha: 0.68)),
            ),
            if (xm.statusMessage.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: (state == XiaomiLoginState.error ? cs.error : cs.primary)
                      .withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  xm.statusMessage,
                  style: TextStyle(
                    fontSize: 12,
                    color: state == XiaomiLoginState.error ? cs.error : cs.onSurface,
                  ),
                ),
              ),
            ],
            if (state == XiaomiLoginState.waitingScan && session != null) ...[
              const SizedBox(height: 12),
              Center(
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.black12),
                      ),
                      child: Image.network(
                        session.qrImageUrl,
                        width: 176,
                        height: 176,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => session.loginUrl.isNotEmpty
                            ? QrImageView(
                                data: session.loginUrl,
                                version: QrVersions.auto,
                                size: 176,
                              )
                            : const SizedBox(
                                width: 176,
                                height: 176,
                                child: Center(child: Icon(Icons.qr_code_2, size: 64)),
                              ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        if (session.loginUrl.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: () =>
                                _copyText(session.loginUrl, '已复制小米扫码授权链接，可在浏览器打开登录'),
                            icon: const Icon(Icons.link, size: 16),
                            label: const Text('复制授权链接'),
                          ),
                        TextButton(
                          onPressed: xm.cancelQrLogin,
                          child: const Text('取消扫码'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            if (latestDay != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  snap!.summary,
                  style: const TextStyle(fontSize: 12.5, height: 1.45),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (!xm.isBound)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: (state == XiaomiLoginState.requestingQr ||
                          state == XiaomiLoginState.exchangingToken)
                      ? null
                      : () => xm.startQrLogin(reportHealth: widget.gateway.reportHealth),
                  icon: (state == XiaomiLoginState.requestingQr ||
                          state == XiaomiLoginState.exchangingToken)
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: Text(
                    state == XiaomiLoginState.waitingScan
                        ? '刷新小米登录二维码'
                        : '扫码绑定小米账号（自动同步）',
                  ),
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: xm.isSyncing ? null : _syncXiaomiCloudNow,
                      icon: xm.isSyncing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cloud_sync_outlined, size: 18),
                      label: Text(xm.isSyncing ? '同步中…' : '立即云端同步并上报'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      await xm.logout();
                      if (!mounted) return;
                      messenger.showSnackBar(const SnackBar(content: Text('已解绑小米账号')));
                    },
                    child: const Text('解绑'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('穿戴设备健康同步')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _buildHealthSummaryCard(),
              const SizedBox(height: 12),
              _buildXiaomiCloudSyncCard(),
              const SizedBox(height: 12),
              if (_isIos) ...[
                _buildAppleWatchCard(),
                const SizedBox(height: 12),
                _buildXiaomiBandCard(),
              ] else ...[
                _buildXiaomiBandCard(),
                const SizedBox(height: 12),
                _buildManualAndSensorCard(),
                const SizedBox(height: 12),
                _buildAppleWatchCard(),
              ],
              if (_isIos) ...[
                const SizedBox(height: 12),
                _buildManualAndSensorCard(),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
