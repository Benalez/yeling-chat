import 'package:flutter/services.dart';

class AstrchatNotifier {
  static const MethodChannel _channel = MethodChannel('com.astrchat/notifier');
  static void Function()? _onBackgroundExpiring;
  static bool _handlerRegistered = false;

  static void setOnBackgroundExpiring(void Function()? handler) {
    _onBackgroundExpiring = handler;
    if (!_handlerRegistered) {
      _handlerRegistered = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onBackgroundExpiring') {
          _onBackgroundExpiring?.call();
        }
      });
    }
  }

  static Future<bool> beginBackgroundKeepAlive() async {
    try {
      final ok = await _channel.invokeMethod<bool>('beginBackgroundKeepAlive');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> endBackgroundKeepAlive() async {
    try {
      await _channel.invokeMethod<void>('endBackgroundKeepAlive');
    } catch (_) {}
  }

  static Future<bool> isPermissionGranted() async {
    try {
      final granted = await _channel.invokeMethod<bool>('isPermissionGranted');
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestPermission() async {
    try {
      final granted = await _channel.invokeMethod<bool>('requestPermission');
      return granted == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> showNotification({
    required int id,
    required String title,
    required String body,
    String channelId = 'astrchat_messages',
    String channelName = '消息通知',
    String payload = '',
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('showNotification', {
        'id': id,
        'title': title,
        'body': body,
        'channelId': channelId,
        'channelName': channelName,
        'payload': payload,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelAll() async {
    try {
      await _channel.invokeMethod<void>('cancelAll');
    } catch (_) {}
  }
}
