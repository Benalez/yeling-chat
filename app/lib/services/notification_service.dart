import 'dart:async';
import 'dart:io';

import 'package:astrchat_notifier/astrchat_notifier.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:local_notifier/local_notifier.dart';
import 'package:shared_preferences/shared_preferences.dart';

class InAppBannerNotice {
  const InAppBannerNotice({
    required this.title,
    required this.body,
    this.isProactive = false,
  });

  final String title;
  final String body;
  final bool isProactive;
}

/// Unified cross-platform notification service:
/// - Android / iOS: zero-dependency native OS notifications via `astrchat_notifier`
/// - Windows / macOS / Linux: native desktop Toast / notification center via `local_notifier`
/// - All platforms: optional QQ-style in-app floating top banner stream
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  static const _enabledKey = 'astrchat_local_notify_enabled_v1';
  static const _previewKey = 'astrchat_local_notify_preview_v1';
  static const _soundKey = 'astrchat_local_notify_sound_v1';
  static const _iosKeepAliveKey = 'astrchat_ios_persistent_keepalive_v1';

  final StreamController<InAppBannerNotice> _bannerController =
      StreamController<InAppBannerNotice>.broadcast();

  Stream<InAppBannerNotice> get onInAppBanner => _bannerController.stream;

  bool _initialized = false;
  bool _desktopReady = false;
  bool enabled = true;
  bool showPreview = true;
  String localSound = 'calypso';
  bool iosPersistentKeepAlive = false;
  int _nextId = 1000;

  bool get isIos => !kIsWeb && Platform.isIOS;

  bool get isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  bool get isDesktop => !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  String get platformLabel {
    if (kIsWeb) return 'Web 浏览器';
    if (Platform.isIOS) return 'iOS 系统通知 + Bark';
    if (Platform.isAndroid) return 'Android 系统通知 + ntfy/Webhook';
    if (Platform.isWindows) return 'Windows 系统 Toast 通知';
    if (Platform.isMacOS) return 'macOS 通知中心';
    if (Platform.isLinux) return 'Linux 桌面通知';
    return '本机通知';
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(_enabledKey) ?? true;
      showPreview = prefs.getBool(_previewKey) ?? true;
      localSound = prefs.getString(_soundKey) ?? 'calypso';
      iosPersistentKeepAlive = prefs.getBool(_iosKeepAliveKey) ?? false;
    } catch (_) {}

    if (isIos) {
      unawaited(AstrchatNotifier.setPersistentBackgroundKeepAlive(iosPersistentKeepAlive));
    }

    if (isDesktop) {
      try {
        await localNotifier.setup(
          appName: 'AstrChat',
          shortcutPolicy: ShortcutPolicy.requireCreate,
        );
        _desktopReady = true;
      } catch (_) {
        _desktopReady = false;
      }
    }
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, value);
    } catch (_) {}
  }

  Future<void> setShowPreview(bool value) async {
    showPreview = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_previewKey, value);
    } catch (_) {}
  }

  Future<void> setLocalSound(String value) async {
    final clean = value.trim().isEmpty ? 'calypso' : value.trim();
    localSound = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_soundKey, clean);
    } catch (_) {}
  }

  /// Toggles continuous iOS background audio keep-alive so the app stays connected
  /// and delivers its own native notifications (with Calypso sound) instead of Bark.
  Future<bool> setIosPersistentKeepAlive(bool value) async {
    await init();
    iosPersistentKeepAlive = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_iosKeepAliveKey, value);
    } catch (_) {}
    if (value && !enabled) {
      await setEnabled(true);
    }
    if (!isIos) return true;
    if (value) {
      await requestPermission();
    }
    return AstrchatNotifier.setPersistentBackgroundKeepAlive(value);
  }

  Future<bool> isPermissionGranted() async {
    if (kIsWeb) return false;
    if (isMobile) return AstrchatNotifier.isPermissionGranted();
    if (isDesktop) return _desktopReady;
    return false;
  }

  Future<bool> requestPermission() async {
    await init();
    if (kIsWeb) return false;
    if (isMobile) return AstrchatNotifier.requestPermission();
    if (isDesktop) return _desktopReady;
    return false;
  }

  /// Shows a native OS notification on Android/iOS/Windows/macOS/Linux,
  /// and optionally emits a QQ-style in-app top banner.
  Future<bool> showNotification({
    required String title,
    required String body,
    bool isProactive = false,
    bool emitInAppBanner = false,
    bool ignoreEnabledToggle = false,
    String? soundOverride,
  }) async {
    await init();
    if (!enabled && !ignoreEnabledToggle) return false;

    final resolvedTitle = title.trim().isEmpty ? 'AstrChat' : title.trim();
    final resolvedBody = showPreview
        ? (body.trim().isEmpty ? '发来了一条新消息' : body.trim())
        : '发来了一条新消息';

    if (emitInAppBanner) {
      _bannerController.add(
        InAppBannerNotice(
          title: resolvedTitle,
          body: resolvedBody,
          isProactive: isProactive,
        ),
      );
    }

    if (kIsWeb) return emitInAppBanner;

    if (isMobile) {
      final granted = await AstrchatNotifier.isPermissionGranted();
      if (!granted) {
        final req = await AstrchatNotifier.requestPermission();
        if (!req) return false;
      }
      _nextId = (_nextId + 1) % 100000;
      return AstrchatNotifier.showNotification(
        id: 1000 + _nextId,
        title: resolvedTitle,
        body: resolvedBody,
        channelId: isProactive ? 'astrchat_proactive' : 'astrchat_messages',
        channelName: isProactive ? '伙伴主动消息' : '聊天消息通知',
        sound: soundOverride ?? localSound,
      );
    }

    if (isDesktop) {
      if (!_desktopReady) {
        try {
          await localNotifier.setup(
            appName: 'AstrChat',
            shortcutPolicy: ShortcutPolicy.requireCreate,
          );
          _desktopReady = true;
        } catch (_) {
          return false;
        }
      }
      try {
        final notice = LocalNotification(
          title: resolvedTitle,
          body: resolvedBody,
        );
        await notice.show();
        return true;
      } catch (_) {
        return false;
      }
    }

    return false;
  }
}
