import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pure Dart implementation of Xiaomi Passport + Mi Fitness (`hlth.io.mi.com`)
/// RC4/SHA-1 encrypted transport and SHA-256 signed-nonce key derivation.
class XiaomiMiCrypto {
  const XiaomiMiCrypto._();

  static Uint8List rc4Crypt(Uint8List key, Uint8List data, {int skip = 1024}) {
    if (key.isEmpty) {
      throw ArgumentError('RC4 key must not be empty');
    }
    final s = List<int>.generate(256, (i) => i);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + s[i] + key[i % key.length]) & 0xFF;
      final tmp = s[i];
      s[i] = s[j];
      s[j] = tmp;
    }

    var i = 0;
    j = 0;
    for (var k = 0; k < skip; k++) {
      i = (i + 1) & 0xFF;
      j = (j + s[i]) & 0xFF;
      final tmp = s[i];
      s[i] = s[j];
      s[j] = tmp;
    }

    final out = Uint8List(data.length);
    for (var idx = 0; idx < data.length; idx++) {
      i = (i + 1) & 0xFF;
      j = (j + s[i]) & 0xFF;
      final tmp = s[i];
      s[i] = s[j];
      s[j] = tmp;
      out[idx] = data[idx] ^ s[(s[i] + s[j]) & 0xFF];
    }
    return out;
  }

  static String generateNonce() {
    final rng = Random.secure();
    final bytes = Uint8List(12);
    for (var i = 0; i < 8; i++) {
      bytes[i] = rng.nextInt(256);
    }
    final minutes = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    bytes[8] = (minutes >> 24) & 0xFF;
    bytes[9] = (minutes >> 16) & 0xFF;
    bytes[10] = (minutes >> 8) & 0xFF;
    bytes[11] = minutes & 0xFF;
    return base64Encode(bytes);
  }

  static String computeSignedNonce(String ssecurity, String nonce) {
    final combined = <int>[
      ...base64Decode(ssecurity),
      ...base64Decode(nonce),
    ];
    return base64Encode(sha256.convert(combined).bytes);
  }

  static String sha1Base64(String message) {
    return base64Encode(sha1.convert(utf8.encode(message)).bytes);
  }

  static String buildSigMessage(
    String method,
    String urlPath,
    Map<String, String> params,
    String signedNonce,
  ) {
    final normalizedPath = urlPath.startsWith('/') ? urlPath : '/$urlPath';
    final parts = <String>[method.toUpperCase(), normalizedPath];
    final keys = params.keys.toList()..sort();
    for (final k in keys) {
      parts.add('$k=${params[k]}');
    }
    parts.add(signedNonce);
    return parts.join('&');
  }

  static Map<String, String> rc4StreamEncryptValues(
    Uint8List keyBytes,
    List<MapEntry<String, String>> sortedEntries,
  ) {
    final byteChunks = <Uint8List>[];
    var totalLen = 0;
    for (final entry in sortedEntries) {
      final encoded = Uint8List.fromList(utf8.encode(entry.value));
      byteChunks.add(encoded);
      totalLen += encoded.length;
    }
    final allBytes = Uint8List(totalLen);
    var offset = 0;
    for (final chunk in byteChunks) {
      allBytes.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }

    final encryptedAll = rc4Crypt(keyBytes, allBytes, skip: 1024);
    final result = <String, String>{};
    var pos = 0;
    for (var i = 0; i < sortedEntries.length; i++) {
      final len = byteChunks[i].length;
      result[sortedEntries[i].key] = base64Encode(encryptedAll.sublist(pos, pos + len));
      pos += len;
    }
    return result;
  }

  static Map<String, String> buildEncryptedParamsWithNonce({
    required String method,
    required String urlPath,
    required String ssecurity,
    required String nonce,
    Map<String, dynamic>? params,
  }) {
    final snonce = computeSignedNonce(ssecurity, nonce);
    final snonceBytes = Uint8List.fromList(base64Decode(snonce));

    final rawTree = <String, String>{};
    if (params != null && params.isNotEmpty) {
      rawTree['data'] = jsonEncode(params);
    }

    final rc4Msg = buildSigMessage(method, urlPath, rawTree, snonce);
    rawTree['rc4_hash__'] = sha1Base64(rc4Msg);

    final sortedEntries = rawTree.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final encryptedValues = rc4StreamEncryptValues(snonceBytes, sortedEntries);

    final sigMsg = buildSigMessage(method, urlPath, encryptedValues, snonce);
    final signature = sha1Base64(sigMsg);

    return <String, String>{
      ...encryptedValues,
      'signature': signature,
      '_nonce': nonce,
    };
  }

  static Map<String, String> buildEncryptedParams({
    required String method,
    required String urlPath,
    required String ssecurity,
    Map<String, dynamic>? params,
  }) {
    return buildEncryptedParamsWithNonce(
      method: method,
      urlPath: urlPath,
      ssecurity: ssecurity,
      nonce: generateNonce(),
      params: params,
    );
  }

  static dynamic decryptResponse(String ssecurity, String nonce, String ciphertextB64) {
    final snonce = computeSignedNonce(ssecurity, nonce);
    final key = Uint8List.fromList(base64Decode(snonce));
    final plainBytes = rc4Crypt(key, Uint8List.fromList(base64Decode(ciphertextB64)), skip: 1024);
    final plain = utf8.decode(plainBytes);
    try {
      return jsonDecode(plain);
    } catch (_) {
      return plain;
    }
  }
}

class XiaomiHealthToken {
  const XiaomiHealthToken({
    required this.userId,
    required this.cUserId,
    required this.ssecurity,
    required this.serviceToken,
    required this.passToken,
    required this.deviceId,
    required this.updatedAtIso,
  });

  final String userId;
  final String cUserId;
  final String ssecurity;
  final String serviceToken;
  final String passToken;
  final String deviceId;
  final String updatedAtIso;

  bool get isValid =>
      userId.isNotEmpty && ssecurity.isNotEmpty && serviceToken.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'c_user_id': cUserId,
        'ssecurity': ssecurity,
        'service_token': serviceToken,
        'pass_token': passToken,
        'device_id': deviceId,
        'updated_at': updatedAtIso,
      };

  static XiaomiHealthToken? fromJson(Map<String, dynamic> json) {
    final userId = (json['user_id'] ?? '').toString().trim();
    final ssecurity = (json['ssecurity'] ?? '').toString().trim();
    final serviceToken = (json['service_token'] ?? '').toString().trim();
    if (userId.isEmpty || ssecurity.isEmpty || serviceToken.isEmpty) {
      return null;
    }
    return XiaomiHealthToken(
      userId: userId,
      cUserId: (json['c_user_id'] ?? '').toString().trim(),
      ssecurity: ssecurity,
      serviceToken: serviceToken,
      passToken: (json['pass_token'] ?? '').toString().trim(),
      deviceId: (json['device_id'] ?? '').toString().trim(),
      updatedAtIso: (json['updated_at'] ?? '').toString().trim(),
    );
  }
}

class XiaomiQrSession {
  const XiaomiQrSession({
    required this.qrImageUrl,
    required this.loginUrl,
    required this.longPollingUrl,
    required this.expiresAt,
  });

  final String qrImageUrl;
  final String loginUrl;
  final String longPollingUrl;
  final DateTime expiresAt;
}

class XiaomiDayRecord {
  const XiaomiDayRecord({
    required this.day,
    required this.isToday,
    this.steps,
    this.distanceM,
    this.activityCalories,
    this.sleepMinutes,
    this.sleepScore,
    this.deepMinutes,
    this.remMinutes,
    this.awakeMinutes,
    this.avgHr,
    this.restingHr,
    this.maxHr,
    this.minHr,
    this.intensityMinutes,
    this.standCount,
    this.spo2Avg,
    this.spo2Min,
  });

  final String day;
  final bool isToday;
  final int? steps;
  final int? distanceM;
  final int? activityCalories;
  final int? sleepMinutes;
  final int? sleepScore;
  final int? deepMinutes;
  final int? remMinutes;
  final int? awakeMinutes;
  final int? avgHr;
  final int? restingHr;
  final int? maxHr;
  final int? minHr;
  final int? intensityMinutes;
  final int? standCount;
  final int? spo2Avg;
  final int? spo2Min;

  Map<String, dynamic> toJson() => {
        'day': day,
        'is_today': isToday,
        if (steps != null) 'steps': steps,
        if (distanceM != null) 'distance_m': distanceM,
        if (activityCalories != null) 'activity_calories': activityCalories,
        if (sleepMinutes != null) 'sleep_minutes': sleepMinutes,
        if (sleepScore != null) 'sleep_score': sleepScore,
        if (deepMinutes != null) 'deep_minutes': deepMinutes,
        if (remMinutes != null) 'rem_minutes': remMinutes,
        if (awakeMinutes != null) 'awake_minutes': awakeMinutes,
        if (avgHr != null) 'avg_hr': avgHr,
        if (restingHr != null) 'resting_hr': restingHr,
        if (maxHr != null) 'max_hr': maxHr,
        if (minHr != null) 'min_hr': minHr,
        if (intensityMinutes != null) 'intensity_minutes': intensityMinutes,
        if (standCount != null) 'stand_count': standCount,
        if (spo2Avg != null) 'spo2_avg': spo2Avg,
        if (spo2Min != null) 'spo2_min': spo2Min,
      };

  static XiaomiDayRecord fromJson(Map<String, dynamic> json) {
    int? intOrNull(dynamic v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    return XiaomiDayRecord(
      day: (json['day'] ?? '').toString(),
      isToday: json['is_today'] == true,
      steps: intOrNull(json['steps']),
      distanceM: intOrNull(json['distance_m']),
      activityCalories: intOrNull(json['activity_calories']),
      sleepMinutes: intOrNull(json['sleep_minutes']),
      sleepScore: intOrNull(json['sleep_score']),
      deepMinutes: intOrNull(json['deep_minutes']),
      remMinutes: intOrNull(json['rem_minutes']),
      awakeMinutes: intOrNull(json['awake_minutes']),
      avgHr: intOrNull(json['avg_hr']),
      restingHr: intOrNull(json['resting_hr']),
      maxHr: intOrNull(json['max_hr']),
      minHr: intOrNull(json['min_hr']),
      intensityMinutes: intOrNull(json['intensity_minutes']),
      standCount: intOrNull(json['stand_count']),
      spo2Avg: intOrNull(json['spo2_avg']),
      spo2Min: intOrNull(json['spo2_min']),
    );
  }

  /// Converts this Mi Fitness cloud daily summary into `/api/v1/health/report` payload fields.
  Map<String, dynamic> toGatewayHealthPayload() {
    double? roundHours(int? mins) =>
        mins != null && mins > 0 ? double.parse((mins / 60.0).toStringAsFixed(2)) : null;
    final sleepHours = roundHours(sleepMinutes);
    final deepHours = roundHours(deepMinutes);
    final remHours = roundHours(remMinutes);

    final payload = <String, dynamic>{
      'source': 'xiaomi_health_cloud',
      'recorded_at': day,
    };
    if (steps != null) payload['steps'] = steps;
    if (avgHr != null) payload['latest_bpm'] = avgHr;
    if (restingHr != null) payload['resting_bpm'] = restingHr;
    if (sleepHours != null) payload['sleep_hours'] = sleepHours;
    if (deepHours != null) payload['sleep_deep_hours'] = deepHours;
    if (remHours != null) payload['sleep_rem_hours'] = remHours;
    if (spo2Avg != null) payload['blood_oxygen'] = spo2Avg;
    if (activityCalories != null) payload['active_energy_kcal'] = activityCalories;
    if (intensityMinutes != null) payload['exercise_minutes'] = intensityMinutes;
    if (distanceM != null && distanceM! > 0) {
      payload['distance_km'] = double.parse((distanceM! / 1000.0).toStringAsFixed(2));
    }
    if (standCount != null) payload['stand_count'] = standCount;
    return payload;
  }
}

class XiaomiSyncSnapshot {
  const XiaomiSyncSnapshot({
    required this.observedAtIso,
    required this.userId,
    required this.days,
    required this.summary,
  });

  final String observedAtIso;
  final String userId;
  final List<XiaomiDayRecord> days;
  final String summary;

  XiaomiDayRecord? get latestDay => days.isNotEmpty ? days.last : null;

  DateTime? get observedAt => DateTime.tryParse(observedAtIso);

  Map<String, dynamic> toJson() => {
        'observed_at': observedAtIso,
        'user_id': userId,
        'days': days.map((d) => d.toJson()).toList(),
        'summary': summary,
      };

  static XiaomiSyncSnapshot? fromJson(Map<String, dynamic> json) {
    final rawDays = json['days'];
    final days = <XiaomiDayRecord>[];
    if (rawDays is List) {
      for (final item in rawDays) {
        if (item is Map<String, dynamic>) {
          days.add(XiaomiDayRecord.fromJson(item));
        } else if (item is Map) {
          days.add(XiaomiDayRecord.fromJson(item.map((k, v) => MapEntry(k.toString(), v))));
        }
      }
    }
    return XiaomiSyncSnapshot(
      observedAtIso: (json['observed_at'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      days: days,
      summary: (json['summary'] ?? '').toString(),
    );
  }
}

enum XiaomiLoginState {
  idle,
  requestingQr,
  waitingScan,
  exchangingToken,
  bound,
  error,
}

class _XiaomiTokenExpiredException implements Exception {
  const _XiaomiTokenExpiredException();
}

/// Client-side Xiaomi Mi Fitness (`hlth.io.mi.com`) QR login & health aggregation service.
/// Credentials stay strictly inside local device `SharedPreferences` and are never uploaded.
class XiaomiHealthService extends ChangeNotifier {
  XiaomiHealthService._();

  static final XiaomiHealthService instance = XiaomiHealthService._();

  static const _tokenPrefsKey = 'astrchat_xiaomi_health_token_v1';
  static const _snapshotPrefsKey = 'astrchat_xiaomi_health_snapshot_v1';
  static const _serviceSid = 'miothealth';
  static const _stsHealthUrl = 'https://sts-hlth.io.mi.com/healthapp/sts';
  static const _qrLoginEndpoint = 'https://account.xiaomi.com/longPolling/loginUrl';
  static const _serviceLoginEndpoint = 'https://account.xiaomi.com/pass/serviceLogin';
  static const _healthApiBase = 'https://hlth.io.mi.com';
  static const _aggregatedPath = '/app/v1/data/get_aggregated_fitness_data_by_time';
  static const _aggregatedKeys = <String>[
    'steps',
    'sleep',
    'heart_rate',
    'calories',
    'intensity',
    'valid_stand',
    'spo2',
  ];
  static const _loginUa =
      'Dalvik/2.1.0 (Linux; U; Android 12; V2284A Build/ab8c0d1.1) '
      'APP/mi.health APPV/353001 MK/VjIyODRB SDKV/5.3.0.release.68 '
      'CPN/com.mi.health PassportSDK/';
  static const _apiUa = 'Android-12-3.53.1-vivo-V2284A';
  static const Duration autoSyncInterval = Duration(minutes: 10);

  bool _initialized = false;
  XiaomiHealthToken? _token;
  XiaomiSyncSnapshot? _snapshot;
  XiaomiLoginState _loginState = XiaomiLoginState.idle;
  String _statusMessage = '';
  XiaomiQrSession? _activeQrSession;
  bool _syncing = false;
  int _loginGeneration = 0;

  bool get isBound => _token?.isValid == true;
  XiaomiHealthToken? get token => _token;
  XiaomiSyncSnapshot? get snapshot => _snapshot;
  XiaomiLoginState get loginState => _loginState;
  String get statusMessage => _statusMessage;
  XiaomiQrSession? get activeQrSession => _activeQrSession;
  bool get isSyncing => _syncing;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawToken = prefs.getString(_tokenPrefsKey);
      if (rawToken != null && rawToken.isNotEmpty) {
        final decoded = jsonDecode(rawToken);
        if (decoded is Map<String, dynamic>) {
          _token = XiaomiHealthToken.fromJson(decoded);
        }
      }
      final rawSnap = prefs.getString(_snapshotPrefsKey);
      if (rawSnap != null && rawSnap.isNotEmpty) {
        final decoded = jsonDecode(rawSnap);
        if (decoded is Map<String, dynamic>) {
          _snapshot = XiaomiSyncSnapshot.fromJson(decoded);
        }
      }
    } catch (_) {}
    if (_token?.isValid == true) {
      _loginState = XiaomiLoginState.bound;
      _statusMessage = '已绑定小米账号 ${_token!.userId}';
    }
    notifyListeners();
  }

  Future<void> _saveToken(XiaomiHealthToken? token) async {
    _token = token;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (token == null) {
        await prefs.remove(_tokenPrefsKey);
      } else {
        await prefs.setString(_tokenPrefsKey, jsonEncode(token.toJson()));
      }
    } catch (_) {}
  }

  Future<void> _saveSnapshot(XiaomiSyncSnapshot? snapshot) async {
    _snapshot = snapshot;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (snapshot == null) {
        await prefs.remove(_snapshotPrefsKey);
      } else {
        await prefs.setString(_snapshotPrefsKey, jsonEncode(snapshot.toJson()));
      }
    } catch (_) {}
  }

  String _randomDeviceId() {
    final rng = Random.secure();
    final buf = StringBuffer('an_');
    for (var i = 0; i < 32; i++) {
      buf.write(rng.nextInt(16).toRadixString(16));
    }
    return buf.toString();
  }

  Map<String, dynamic> _parseMiResponse(String raw) {
    var body = raw.trim();
    const prefix = '&&&START&&&';
    if (body.startsWith(prefix)) {
      body = body.substring(prefix.length).trim();
    }
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) {
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    }
    throw const FormatException('小米响应非 JSON 对象');
  }

  Future<Map<String, dynamic>> _httpGetPlain(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 30),
    bool followRedirects = true,
  }) async {
    if (kIsWeb) {
      throw UnsupportedError('Web 端不支持直接访问小米云端健康接口');
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.followRedirects = followRedirects;
      headers?.forEach((k, v) => req.headers.set(k, v));
      final resp = await req.close().timeout(timeout);
      final body = await utf8.decodeStream(resp).timeout(timeout);
      return {
        'status': resp.statusCode,
        'body': body,
        'setCookies': resp.headers[HttpHeaders.setCookieHeader] ?? const <String>[],
        'location': resp.headers.value(HttpHeaders.locationHeader) ?? '',
      };
    } finally {
      client.close(force: true);
    }
  }

  String? _extractCookieValue(List<String> setCookies, String name) {
    final pattern = RegExp('(?:^|,\\s*)${RegExp.escape(name)}=([^;]+)');
    for (final line in setCookies) {
      final m = pattern.firstMatch(line);
      if (m != null) {
        final v = m.group(1)?.trim() ?? '';
        if (v.isNotEmpty) return v;
      }
    }
    return null;
  }

  Future<String> _extractServiceToken(String locationUrl, {String cookieHeader = ''}) async {
    var nextUrl = locationUrl;
    for (var hop = 0; hop < 5; hop++) {
      final uri = Uri.parse(nextUrl);
      final qpToken = uri.queryParameters['serviceToken'] ?? '';
      if (qpToken.isNotEmpty) return qpToken;

      final res = await _httpGetPlain(
        uri,
        headers: {
          'User-Agent': _loginUa,
          if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        },
        followRedirects: false,
      );
      final setCookies = (res['setCookies'] as List).cast<String>();
      final cookieToken = _extractCookieValue(setCookies, 'serviceToken');
      if (cookieToken != null && cookieToken.isNotEmpty) {
        return cookieToken;
      }
      final loc = (res['location'] ?? '').toString();
      if (loc.isNotEmpty) {
        final redirectedToken = Uri.tryParse(loc)?.queryParameters['serviceToken'] ?? '';
        if (redirectedToken.isNotEmpty) return redirectedToken;
        nextUrl = uri.resolve(loc).toString();
        continue;
      }
      break;
    }
    throw StateError('未能从小米认证响应中提取 serviceToken');
  }

  Future<void> startQrLogin({
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? reportHealth,
  }) async {
    await init();
    if (kIsWeb) {
      _loginState = XiaomiLoginState.error;
      _statusMessage = 'Web 端暂不支持直连小米账号，请在 Android / iOS 客户端扫码';
      notifyListeners();
      return;
    }

    final gen = ++_loginGeneration;
    _activeQrSession = null;
    _loginState = XiaomiLoginState.requestingQr;
    _statusMessage = '正在向小米账号申请登录二维码…';
    notifyListeners();

    try {
      final qrUri = Uri.parse(_qrLoginEndpoint).replace(
        queryParameters: {
          '_qrsize': '480',
          'qs': '%3Fsid%3D$_serviceSid%26_json%3Dtrue',
          'callback': _stsHealthUrl,
          '_hasLogo': 'false',
          'sid': _serviceSid,
          'serviceParam': '',
          '_locale': 'zh_CN',
          '_dc': '${DateTime.now().millisecondsSinceEpoch}',
        },
      );
      final res = await _httpGetPlain(
        qrUri,
        headers: {
          'User-Agent': _loginUa,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
      );
      if (gen != _loginGeneration) return;
      final status = res['status'] as int;
      if (status != 200) {
        throw StateError('获取二维码失败: HTTP $status');
      }
      final data = _parseMiResponse(res['body'] as String);
      final qrUrl = (data['qr'] ?? '').toString().trim();
      final loginUrl = (data['loginUrl'] ?? '').toString().trim();
      final lpUrl = (data['lp'] ?? '').toString().trim();
      final timeoutSec = (data['timeout'] as num?)?.toInt() ?? 300;
      if (qrUrl.isEmpty || lpUrl.isEmpty) {
        throw StateError('小米未返回有效二维码链接');
      }

      _activeQrSession = XiaomiQrSession(
        qrImageUrl: qrUrl,
        loginUrl: loginUrl,
        longPollingUrl: lpUrl,
        expiresAt: DateTime.now().add(Duration(seconds: timeoutSec.clamp(60, 300))),
      );
      _loginState = XiaomiLoginState.waitingScan;
      _statusMessage = '请使用小米账号 App / 小米运动健康或微信扫一扫登录';
      notifyListeners();

      unawaited(_pollQrLogin(gen, _activeQrSession!, reportHealth: reportHealth));
    } catch (e) {
      if (gen != _loginGeneration) return;
      _activeQrSession = null;
      _loginState = XiaomiLoginState.error;
      _statusMessage = '获取二维码失败：$e';
      notifyListeners();
    }
  }

  Future<void> _pollQrLogin(
    int gen,
    XiaomiQrSession session, {
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? reportHealth,
  }) async {
    while (gen == _loginGeneration) {
      if (DateTime.now().isAfter(session.expiresAt)) {
        _activeQrSession = null;
        _loginState = XiaomiLoginState.error;
        _statusMessage = '二维码已过期，请点击重新生成';
        notifyListeners();
        return;
      }
      try {
        final res = await _httpGetPlain(
          Uri.parse(session.longPollingUrl),
          headers: {'User-Agent': _loginUa},
          timeout: const Duration(seconds: 65),
        );
        if (gen != _loginGeneration) return;
        final status = res['status'] as int;
        if (status != 200) {
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }

        _loginState = XiaomiLoginState.exchangingToken;
        _statusMessage = '扫码成功，正在换取健康数据授权…';
        notifyListeners();

        final data = _parseMiResponse(res['body'] as String);
        final ssecurity = (data['ssecurity'] ?? '').toString().trim();
        final userId = (data['userId'] ?? '').toString().trim();
        final passToken = (data['passToken'] ?? '').toString().trim();
        final cUserId = (data['cUserId'] ?? '').toString().trim();
        final location = (data['location'] ?? '').toString().trim();
        if (ssecurity.isEmpty || userId.isEmpty || location.isEmpty) {
          throw StateError('小米登录响应缺少必要凭证字段');
        }

        final serviceToken = await _extractServiceToken(location);
        if (gen != _loginGeneration) return;

        final newToken = XiaomiHealthToken(
          userId: userId,
          cUserId: cUserId,
          ssecurity: ssecurity,
          serviceToken: serviceToken,
          passToken: passToken,
          deviceId: _token?.deviceId.isNotEmpty == true ? _token!.deviceId : _randomDeviceId(),
          updatedAtIso: DateTime.now().toUtc().toIso8601String(),
        );
        await _saveToken(newToken);
        _activeQrSession = null;
        _loginState = XiaomiLoginState.bound;
        _statusMessage = '已绑定小米账号 $userId，正在拉取手环/健康数据…';
        notifyListeners();

        await syncNow(pushToGateway: reportHealth != null, reportHealth: reportHealth);
        return;
      } on TimeoutException {
        if (gen != _loginGeneration) return;
        continue;
      } catch (e) {
        if (gen != _loginGeneration) return;
        if (e is SocketException || e is HttpException) {
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        _activeQrSession = null;
        _loginState = XiaomiLoginState.error;
        _statusMessage = '扫码登录失败：$e';
        notifyListeners();
        return;
      }
    }
  }

  void cancelQrLogin() {
    _loginGeneration++;
    _activeQrSession = null;
    if (!isBound) {
      _loginState = XiaomiLoginState.idle;
      _statusMessage = '已取消扫码登录';
    } else {
      _loginState = XiaomiLoginState.bound;
    }
    notifyListeners();
  }

  Future<void> logout() async {
    _loginGeneration++;
    _activeQrSession = null;
    await _saveToken(null);
    await _saveSnapshot(null);
    _loginState = XiaomiLoginState.idle;
    _statusMessage = '已解除小米运动健康绑定并清除本地凭证';
    notifyListeners();
  }

  Future<void> _refreshToken() async {
    final cur = _token;
    if (cur == null || cur.passToken.isEmpty || cur.userId.isEmpty) {
      throw StateError('登录凭证已过期且缺少 passToken，请重新扫码绑定');
    }
    final devId = cur.deviceId.isNotEmpty ? cur.deviceId : _randomDeviceId();
    final cookieHeader = 'passToken=${cur.passToken}; deviceId=$devId; userId=${cur.userId}';
    final loginUri = Uri.parse(_serviceLoginEndpoint).replace(
      queryParameters: const {'_json': 'true', 'sid': _serviceSid},
    );
    final res = await _httpGetPlain(
      loginUri,
      headers: {
        'User-Agent': _loginUa,
        'Cookie': cookieHeader,
      },
      followRedirects: false,
    );
    if ((res['status'] as int) != 200) {
      throw StateError('刷新凭证失败: HTTP ${res['status']}');
    }
    final data = _parseMiResponse(res['body'] as String);
    final ssecurity = (data['ssecurity'] ?? '').toString().trim();
    final location = (data['location'] ?? '').toString().trim();
    final nonceVal = (data['nonce'] ?? '').toString().trim();
    final cUserId = (data['cUserId'] ?? cur.cUserId).toString().trim();
    if (ssecurity.isEmpty || location.isEmpty) {
      throw StateError('passToken 已失效，请重新扫码绑定小米账号');
    }
    final clientSign = Uri.encodeComponent(
      base64Encode(sha1.convert(utf8.encode('nonce=$nonceVal&$ssecurity')).bytes),
    );
    final fullUrl = '$location&clientSign=$clientSign';
    final serviceToken = await _extractServiceToken(fullUrl, cookieHeader: cookieHeader);

    await _saveToken(
      XiaomiHealthToken(
        userId: cur.userId,
        cUserId: cUserId,
        ssecurity: ssecurity,
        serviceToken: serviceToken,
        passToken: cur.passToken,
        deviceId: devId,
        updatedAtIso: DateTime.now().toUtc().toIso8601String(),
      ),
    );
  }

  Future<Map<String, dynamic>> _encryptedGet(
    String path,
    Map<String, dynamic> params, {
    bool allowRefresh = true,
  }) async {
    final tok = _token;
    if (tok == null || !tok.isValid) {
      throw StateError('尚未绑定小米账号');
    }

    final encParams = XiaomiMiCrypto.buildEncryptedParams(
      method: 'GET',
      urlPath: path,
      ssecurity: tok.ssecurity,
      params: params,
    );
    final nonce = encParams['_nonce']!;
    final uri = Uri.parse('$_healthApiBase$path').replace(queryParameters: encParams);
    final cookieHeader = 'cUserId=${tok.cUserId}; serviceToken=${tok.serviceToken}';

    try {
      final res = await _httpGetPlain(
        uri,
        headers: {
          'User-Agent': _apiUa,
          'region_tag': 'cn',
          'handleparams': 'true',
          'Cookie': cookieHeader,
        },
      );
      final status = res['status'] as int;
      if (status == 401) {
        throw const _XiaomiTokenExpiredException();
      }
      if (status != 200) {
        throw StateError('小米健康接口异常: HTTP $status');
      }
      final decrypted = XiaomiMiCrypto.decryptResponse(tok.ssecurity, nonce, res['body'] as String);
      if (decrypted is Map<String, dynamic>) return decrypted;
      if (decrypted is Map) {
        return decrypted.map((k, v) => MapEntry(k.toString(), v));
      }
      throw StateError('小米健康响应解密格式异常');
    } on _XiaomiTokenExpiredException {
      if (!allowRefresh) {
        rethrow;
      }
      await _refreshToken();
      return _encryptedGet(path, params, allowRefresh: false);
    }
  }

  int? _asInt(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  String _bucketDay(dynamic value) {
    final stamp = _asInt(value);
    if (stamp == null || stamp <= 0) return '';
    final ms = stamp > 1000000000000 ? stamp : stamp * 1000;
    final local = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _todayIsoDate() {
    final now = DateTime.now().toLocal();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  XiaomiDayRecord _buildDayRow(String day, Map<String, Map<String, dynamic>> values, String todayStr) {
    final steps = values['steps'] ?? const <String, dynamic>{};
    final sleep = values['sleep'] ?? const <String, dynamic>{};
    final heart = values['heart_rate'] ?? const <String, dynamic>{};
    final calories = values['calories'] ?? const <String, dynamic>{};
    final intensity = values['intensity'] ?? const <String, dynamic>{};
    final stand = values['valid_stand'] ?? const <String, dynamic>{};
    final spo2 = values['spo2'] ?? const <String, dynamic>{};
    return XiaomiDayRecord(
      day: day,
      isToday: day == todayStr,
      steps: _asInt(steps['steps']),
      distanceM: _asInt(steps['distance']),
      activityCalories: _asInt(calories['calories']) ?? _asInt(steps['calories']),
      sleepMinutes: _asInt(sleep['total_duration']),
      sleepScore: _asInt(sleep['sleep_score']),
      deepMinutes: _asInt(sleep['sleep_deep_duration']),
      remMinutes: _asInt(sleep['sleep_rem_duration']),
      awakeMinutes: _asInt(sleep['sleep_awake_duration']),
      avgHr: _asInt(heart['avg_hr']),
      restingHr: _asInt(heart['avg_rhr']),
      maxHr: _asInt(heart['max_hr']),
      minHr: _asInt(heart['min_hr']),
      intensityMinutes: _asInt(intensity['duration']),
      standCount: _asInt(stand['count']),
      spo2Avg: _asInt(spo2['avg_spo2']),
      spo2Min: _asInt(spo2['min_spo2']),
    );
  }

  String _formatDuration(int? minutes) {
    if (minutes == null || minutes <= 0) return '无记录';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return h > 0 ? '$h 小时 $m 分' : '$m 分';
  }

  String _buildSummaryText(List<XiaomiDayRecord> rows, String userId) {
    if (rows.isEmpty) {
      return '小米运动健康暂无近期云端记录，请先在小米运动健康 App 中同步一次手环/手表数据。';
    }
    final latest = rows.last;
    final lines = <String>[
      '小米运动健康 · ${latest.day}${latest.isToday ? '（今日）' : '（最近记录）'}',
    ];
    final activity = <String>[
      if (latest.steps != null) '步数 ${latest.steps}',
      if (latest.distanceM != null && latest.distanceM! > 0)
        '距离 ${(latest.distanceM! / 1000).toStringAsFixed(2)} km',
      if (latest.activityCalories != null) '活动 ${latest.activityCalories} kcal',
    ];
    if (activity.isNotEmpty) lines.add(activity.join(' · '));

    if (latest.sleepMinutes != null && latest.sleepMinutes! > 0) {
      final sleepParts = <String>['睡眠 ${_formatDuration(latest.sleepMinutes)}'];
      if (latest.deepMinutes != null && latest.deepMinutes! > 0) {
        sleepParts.add('深睡 ${latest.deepMinutes} 分');
      }
      if (latest.sleepScore != null && latest.sleepScore! > 0) {
        sleepParts.add('评分 ${latest.sleepScore}');
      }
      lines.add(sleepParts.join(' · '));
    }

    final vitals = <String>[
      if (latest.avgHr != null) '均心率 ${latest.avgHr} bpm',
      if (latest.restingHr != null) '静息 ${latest.restingHr} bpm',
      if (latest.spo2Avg != null) '血氧 ${latest.spo2Avg}%',
    ];
    if (vitals.isNotEmpty) lines.add(vitals.join(' · '));

    lines.add('账号 $userId · 共拉取 ${rows.length} 天汇总');
    return lines.join('\n');
  }

  Future<XiaomiSyncSnapshot?> syncNow({
    int days = 7,
    bool pushToGateway = false,
    Future<Map<String, dynamic>> Function(Map<String, dynamic>)? reportHealth,
  }) async {
    await init();
    final tok = _token;
    if (tok == null || !tok.isValid || _syncing) {
      return null;
    }

    _syncing = true;
    notifyListeners();
    try {
      final clampedDays = days.clamp(1, 30);
      final now = DateTime.now().toLocal();
      final startMidnight = DateTime(now.year, now.month, now.day)
          .subtract(Duration(days: clampedDays - 1));
      final startSec = startMidnight.millisecondsSinceEpoch ~/ 1000;
      final endSec = (now.millisecondsSinceEpoch ~/ 1000) + 86400;

      final byDay = <String, Map<String, Map<String, dynamic>>>{};
      for (final key in _aggregatedKeys) {
        final resp = await _encryptedGet(_aggregatedPath, {
          'key': key,
          'tag': 'daily_report',
          'start_time': startSec,
          'end_time': endSec,
          'limit': (clampedDays + 1).clamp(1, 31),
        });
        final code = _asInt(resp['code']) ?? -1;
        if (code != 0) continue;
        final result = resp['result'];
        if (result is! Map) continue;
        final list = result['data_list'];
        if (list is! List) continue;
        for (final item in list) {
          if (item is! Map) continue;
          final day = _bucketDay(item['time']);
          if (day.isEmpty) continue;
          final rawValue = item['value'];
          try {
            final parsed = rawValue is Map
                ? rawValue.map((k, v) => MapEntry(k.toString(), v))
                : jsonDecode((rawValue ?? '{}').toString());
            if (parsed is Map) {
              byDay.putIfAbsent(day, () => {})[key] =
                  parsed.map((k, v) => MapEntry(k.toString(), v));
            }
          } catch (_) {}
        }
      }

      final todayStr = _todayIsoDate();
      final sortedDays = byDay.keys.toList()..sort();
      final rows = [
        for (final d in sortedDays) _buildDayRow(d, byDay[d]!, todayStr),
      ];

      final snap = XiaomiSyncSnapshot(
        observedAtIso: DateTime.now().toUtc().toIso8601String(),
        userId: _token?.userId ?? tok.userId,
        days: rows,
        summary: _buildSummaryText(rows, _token?.userId ?? tok.userId),
      );
      await _saveSnapshot(snap);

      if (pushToGateway && reportHealth != null && snap.latestDay != null) {
        await reportHealth(snap.latestDay!.toGatewayHealthPayload());
      }

      _loginState = XiaomiLoginState.bound;
      _statusMessage = snap.latestDay != null
          ? '云端同步成功（${snap.latestDay!.day}）'
          : '已连接小米账号，暂无近期运动健康数据';
      return snap;
    } catch (e) {
      _statusMessage = '云端拉取失败：$e';
      rethrow;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Automatically refreshes Xiaomi cloud health data at most once per `autoSyncInterval`.
  Future<void> autoSyncIfDue(
    Future<Map<String, dynamic>> Function(Map<String, dynamic>) reportHealth,
  ) async {
    await init();
    if (!isBound || _syncing || kIsWeb) return;
    final last = _snapshot?.observedAt;
    if (last != null && DateTime.now().toUtc().difference(last) < autoSyncInterval) {
      return;
    }
    try {
      await syncNow(pushToGateway: true, reportHealth: reportHealth);
    } catch (_) {}
  }
}
