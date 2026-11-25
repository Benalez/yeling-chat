import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../services/gateway_client.dart';
import '../services/notification_service.dart';

/// Shows an interactive sheet to test immediate or delayed proactive companion push notifications
/// across all platforms (Android, iOS, Windows, macOS, Linux, and Bark/ntfy/Webhook).
Future<void> showProactivePushTestSheet(
  BuildContext context,
  GatewayClient gateway,
) async {
  final botName = gateway.profile?.botName ?? 'AI 伙伴';
  final isIos = !kIsWeb && Platform.isIOS;
  final textCtrl = TextEditingController(
    text: '嗨，我是 $botName，刚刚突然想到你了～ 这是一条主动消息推送测试 ✨',
  );
  int delaySeconds = 5;
  bool forcePush = true;
  bool sending = false;

  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 16 + bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.notifications_active_outlined, size: 22),
                      SizedBox(width: 8),
                      Text(
                        '主动消息推送测试',
                        style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '模拟 AI 伙伴主动给你发消息。选「5 秒后」可立即切回桌面/锁屏或最小化窗口，验证系统横幅、锁屏及离线推送。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.7),
                    ),
                  ),
                  if (isIos && !gateway.isDemoMode && !gateway.pushConfigured) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.secondaryContainer.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'iOS 提示：短时后台（约 25 秒内）可直接弹出系统通知；若需要长时间锁屏或退出 App 后也能随时收到主动消息，请在设置页配置免费的 Bark（App Store 下载，1 分钟接入苹果官方 APNs 推送，点横幅直达本页）。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: Theme.of(ctx).colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: textCtrl,
                    maxLines: 2,
                    maxLength: 200,
                    decoration: const InputDecoration(
                      labelText: '测试主动消息内容',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text('触发时机', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('立即发送'),
                        selected: delaySeconds == 0,
                        onSelected: (_) => setSheetState(() => delaySeconds = 0),
                      ),
                      ChoiceChip(
                        label: const Text('5 秒后（推荐测后台/锁屏）'),
                        selected: delaySeconds == 5,
                        onSelected: (_) => setSheetState(() => delaySeconds = 5),
                      ),
                      ChoiceChip(
                        label: const Text('10 秒后'),
                        selected: delaySeconds == 10,
                        onSelected: (_) => setSheetState(() => delaySeconds = 10),
                      ),
                    ],
                  ),
                  if (!gateway.isDemoMode)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('同时强制触发远程推送 (Bark / ntfy / Webhook)', style: TextStyle(fontSize: 13.5)),
                      value: forcePush,
                      onChanged: (v) => setSheetState(() => forcePush = v),
                    ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: sending
                          ? null
                          : () async {
                              setSheetState(() => sending = true);
                              final messenger = ScaffoldMessenger.of(context);
                              try {
                                // Ensure local OS notification permission before firing test.
                                await NotificationService.instance.requestPermission();
                                final res = await gateway.triggerProactiveTest(
                                  text: textCtrl.text.trim(),
                                  delaySeconds: delaySeconds,
                                  forcePush: forcePush,
                                );
                                if (ctx.mounted) Navigator.pop(ctx);
                                final ok = res['ok'] == true;
                                if (!context.mounted) return;
                                if (ok) {
                                  messenger.showSnackBar(
                                    SnackBar(
                                      duration: const Duration(seconds: 4),
                                      content: Text(
                                        delaySeconds > 0
                                            ? '已预约 $delaySeconds 秒后发送主动消息！现在可切回桌面/锁屏等待通知弹窗'
                                            : '已触发主动消息与系统通知测试',
                                      ),
                                    ),
                                  );
                                } else {
                                  messenger.showSnackBar(
                                    SnackBar(content: Text('主动推送测试失败：${res['detail'] ?? '未知错误'}')),
                                  );
                                }
                              } finally {
                                if (ctx.mounted) setSheetState(() => sending = false);
                              }
                            },
                      icon: sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded),
                      label: Text(
                        delaySeconds > 0 ? '预约 $delaySeconds 秒后触发主动推送' : '立即触发主动消息推送',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  } finally {
    textCtrl.dispose();
  }
}
