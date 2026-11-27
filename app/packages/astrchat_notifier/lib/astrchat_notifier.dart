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

  static Future<bool> setPersistentBackgroundKeepAlive(bool enabled) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setPersistentBackgroundKeepAlive', {
        'enabled': enabled,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isPersistentBackgroundKeepAliveActive() async {
    try {
      final active = await _channel.invokeMethod<bool>('isPersistentBackgroundKeepAliveActive');
      return active == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setAndroidBackgroundKeepAlive(bool enabled) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setAndroidBackgroundKeepAlive', {
        'enabled': enabled,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isAndroidBackgroundKeepAliveActive() async {
    try {
      final active = await _channel.invokeMethod<bool>('isAndroidBackgroundKeepAliveActive');
      return active == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isAndroidBatteryOptimizationIgnored() async {
    try {
      final ignored = await _channel.invokeMethod<bool>('isAndroidBatteryOptimizationIgnored');
      return ignored == true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> requestIgnoreAndroidBatteryOptimization() async {
    try {
      final opened = await _channel.invokeMethod<bool>('requestIgnoreAndroidBatteryOptimization');
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> getAndroidNotificationDiagnostics({
    String sound = 'calypso',
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('getAndroidNotificationDiagnostics', {
        'sound': sound,
      });
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<bool> openAndroidNotificationSettings({
    String channelId = 'astrchat_messages',
    String sound = 'calypso',
  }) async {
    try {
      final opened = await _channel.invokeMethod<bool>('openAndroidNotificationSettings', {
        'channelId': channelId,
        'sound': sound,
      });
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openAndroidAutoStartSettings() async {
    try {
      final opened = await _channel.invokeMethod<bool>('openAndroidAutoStartSettings');
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openAndroidBatterySettings() async {
    try {
      final opened = await _channel.invokeMethod<bool>('openAndroidBatterySettings');
      return opened == true;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> getAndroidHealthEnv() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('getAndroidHealthEnv');
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {'available': false};
    } catch (_) {
      return const {'available': false};
    }
  }

  static Future<bool> openAndroidApp(String packageName) async {
    try {
      final ok = await _channel.invokeMethod<bool>('openAndroidApp', {
        'packageName': packageName,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<int?> readAndroidStepCounter() async {
    try {
      final val = await _channel.invokeMethod<dynamic>('readAndroidStepCounter');
      if (val is int) return val;
      if (val is num) return val.toInt();
      return null;
    } catch (_) {
      return null;
    }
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
    String sound = 'calypso',
    String payload = '',
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('showNotification', {
        'id': id,
        'title': title,
        'body': body,
        'channelId': channelId,
        'channelName': channelName,
        'sound': sound,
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
