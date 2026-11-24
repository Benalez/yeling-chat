import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';

/// Shared circular avatar rendering custom bytes or single-character fallback.
class YelingAvatar extends StatelessWidget {
  const YelingAvatar({
    super.key,
    this.avatarBytes,
    required this.fallbackText,
    this.radius = 18,
    this.backgroundColor,
    this.foregroundColor,
  });

  final Uint8List? avatarBytes;
  final String fallbackText;
  final double radius;
  final Color? backgroundColor;
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final palette = YelingPaletteExtension.of(context);
    final hasImage = avatarBytes != null && avatarBytes!.isNotEmpty;
    final trimmed = fallbackText.trim();
    final letter = trimmed.isNotEmpty ? String.fromCharCode(trimmed.runes.first) : 'A';
    return CircleAvatar(
      radius: radius,
      backgroundColor: backgroundColor ?? palette.accent.withValues(alpha: 0.22),
      backgroundImage: hasImage ? MemoryImage(avatarBytes!) : null,
      child: hasImage
          ? null
          : Text(
              letter,
              style: TextStyle(
                color: foregroundColor ?? palette.accent,
                fontWeight: FontWeight.bold,
                fontSize: radius * 0.82,
              ),
            ),
    );
  }
}

/// Pick an image from gallery and upload it as either 'bot' or 'user' avatar on the gateway.
Future<bool> pickAndUploadAvatar(
  BuildContext context,
  GatewayClient gateway, {
  String role = 'bot',
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    maxWidth: 1024,
    imageQuality: 90,
  );
  if (picked == null) return false;
  final ok = await gateway.uploadAvatar(File(picked.path), role: role);
  final label = role == 'user' ? '我的头像' : '伙伴头像';
  messenger?.showSnackBar(
    SnackBar(content: Text(ok ? '已更新$label' : '上传头像失败，请检查网关连接')),
  );
  return ok;
}

Future<bool> pickAndUploadBotAvatar(BuildContext context, GatewayClient gateway) {
  return pickAndUploadAvatar(context, gateway, role: 'bot');
}

/// Reset avatar back to the default letter badge.
Future<bool> resetRoleAvatar(
  BuildContext context,
  GatewayClient gateway, {
  String role = 'bot',
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await gateway.resetAvatar(role: role);
  messenger?.showSnackBar(
    SnackBar(content: Text(ok ? '已恢复默认头像' : '恢复默认头像失败')),
  );
  return ok;
}

Future<bool> resetBotAvatar(BuildContext context, GatewayClient gateway) {
  return resetRoleAvatar(context, gateway, role: 'bot');
}

/// Interactive bottom sheet to preview, change, or reset bot/user avatar.
Future<void> showRoleAvatarSheet(
  BuildContext context,
  GatewayClient gateway,
  String displayName, {
  String role = 'bot',
}) async {
  final bytes = role == 'user' ? gateway.userAvatarBytes : gateway.botAvatarBytes;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(
              children: [
                YelingAvatar(
                  avatarBytes: bytes,
                  fallbackText: displayName,
                  radius: 28,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(displayName, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                      Text(
                        bytes != null ? '已设置自定义头像（云端同步）' : '当前使用默认文字头像',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 16),
          if (bytes != null)
            ListTile(
              leading: const Icon(Icons.zoom_in),
              title: const Text('查看大图'),
              onTap: () {
                Navigator.of(ctx).pop();
                if (!context.mounted) return;
                showDialog<void>(
                  context: context,
                  builder: (dctx) => CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(dctx).pop(),
                    },
                    child: Focus(
                      autofocus: true,
                      child: Dialog.fullscreen(
                        backgroundColor: Colors.black,
                        child: Stack(
                          children: [
                            Center(child: InteractiveViewer(child: Image.memory(bytes))),
                            SafeArea(
                              child: Align(
                                alignment: Alignment.topRight,
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: IconButton.filledTonal(
                                    onPressed: () => Navigator.of(dctx).pop(),
                                    icon: const Icon(Icons.close),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('从相册更换头像'),
            onTap: () async {
              Navigator.of(ctx).pop();
              if (!context.mounted) return;
              await pickAndUploadAvatar(context, gateway, role: role);
            },
          ),
          if (bytes != null)
            ListTile(
              leading: const Icon(Icons.restart_alt),
              title: const Text('恢复默认头像'),
              onTap: () async {
                Navigator.of(ctx).pop();
                if (!context.mounted) return;
                await resetRoleAvatar(context, gateway, role: role);
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

Future<void> showBotAvatarSheet(
  BuildContext context,
  GatewayClient gateway,
  String botName,
) {
  return showRoleAvatarSheet(context, gateway, botName, role: 'bot');
}
