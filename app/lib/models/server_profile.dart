import 'dart:convert';

import 'quick_action.dart';

String normalizeTlsPin(String raw) {
  return raw.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toUpperCase();
}

String formatTlsPin(String raw) {
  final norm = normalizeTlsPin(raw);
  if (norm.isEmpty) return '';
  final buf = StringBuffer();
  for (var i = 0; i < norm.length; i += 2) {
    if (i > 0) buf.write(':');
    final end = (i + 2 <= norm.length) ? i + 2 : norm.length;
    buf.write(norm.substring(i, end));
  }
  return buf.toString();
}

String deriveWsUrl(String httpBase) {
  final trimmed = httpBase.trim().replaceAll(RegExp(r'/+$'), '');
  if (trimmed.startsWith('https://')) {
    return 'wss://${trimmed.substring(8)}/ws';
  }
  if (trimmed.startsWith('http://')) {
    return 'ws://${trimmed.substring(7)}/ws';
  }
  return 'wss://$trimmed/ws';
}

class ServerProfile {
  const ServerProfile({
    required this.id,
    required this.name,
    required this.httpBaseUrl,
    required this.wsUrl,
    required this.accessToken,
    this.tlsSha256 = '',
    this.roomId = 'default',
    this.botName = 'AI 伙伴',
    this.botUin = '100000001',
    this.userName = '我',
    this.userUin = '200000001',
    this.lastReadSeqId = 0,
    this.quickActions = QuickAction.defaults,
  });

  final String id;
  final String name;
  final String httpBaseUrl;
  final String wsUrl;
  final String accessToken;
  final String tlsSha256;
  final String roomId;
  final String botName;
  final String botUin;
  final String userName;
  final String userUin;
  final int lastReadSeqId;
  final List<QuickAction> quickActions;

  String get normalizedPin => normalizeTlsPin(tlsSha256);

  String get cleanRoomId => roomId.trim().isEmpty ? 'default' : roomId.trim();

  bool get isDemo => httpBaseUrl.trim().toLowerCase().startsWith('demo://');

  bool get isSecureHttps => httpBaseUrl.trim().toLowerCase().startsWith('https://');

  static ServerProfile demo() {
    return const ServerProfile(
      id: 'demo_local_preview',
      name: '本地体验模式',
      httpBaseUrl: 'demo://local',
      wsUrl: 'demo://local/ws',
      accessToken: 'demo',
      botName: '星伴 (演示)',
      userName: '我',
      botUin: '100000001',
      userUin: '200000001',
    );
  }

  String get healthWebhookUrl =>
      '$httpBaseUrl/api/v1/health/webhook?token=${Uri.encodeQueryComponent(accessToken)}'
      '${cleanRoomId != 'default' ? '&room=${Uri.encodeQueryComponent(cleanRoomId)}' : ''}';

  ServerProfile copyWith({
    String? id,
    String? name,
    String? httpBaseUrl,
    String? wsUrl,
    String? accessToken,
    String? tlsSha256,
    String? roomId,
    String? botName,
    String? botUin,
    String? userName,
    String? userUin,
    int? lastReadSeqId,
    List<QuickAction>? quickActions,
  }) {
    return ServerProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      httpBaseUrl: httpBaseUrl ?? this.httpBaseUrl,
      wsUrl: wsUrl ?? this.wsUrl,
      accessToken: accessToken ?? this.accessToken,
      tlsSha256: tlsSha256 ?? this.tlsSha256,
      roomId: roomId ?? this.roomId,
      botName: botName ?? this.botName,
      botUin: botUin ?? this.botUin,
      userName: userName ?? this.userName,
      userUin: userUin ?? this.userUin,
      lastReadSeqId: lastReadSeqId ?? this.lastReadSeqId,
      quickActions: quickActions ?? this.quickActions,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'httpBaseUrl': httpBaseUrl,
        'wsUrl': wsUrl,
        'accessToken': accessToken,
        'tlsSha256': tlsSha256,
        'roomId': cleanRoomId,
        'botName': botName,
        'botUin': botUin,
        'userName': userName,
        'userUin': userUin,
        'lastReadSeqId': lastReadSeqId,
        'quickActions': quickActions.map((e) => e.toJson()).toList(),
      };

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    final http = (json['httpBaseUrl'] ?? json['http'] ?? '').toString().trim();
    final ws = (json['wsUrl'] ?? json['ws'] ?? '').toString().trim();
    final bot = (json['botName'] ?? json['name'] ?? 'AI 伙伴').toString().trim();
    return ServerProfile(
      id: (json['id'] ?? '').toString().isNotEmpty
          ? json['id'].toString()
          : 'profile_${DateTime.now().millisecondsSinceEpoch}',
      name: (json['name'] ?? bot).toString().trim().isNotEmpty
          ? (json['name'] ?? bot).toString().trim()
          : 'AI 伙伴',
      httpBaseUrl: http.replaceAll(RegExp(r'/+$'), ''),
      wsUrl: ws.isNotEmpty ? ws : deriveWsUrl(http),
      accessToken: (json['accessToken'] ?? json['token'] ?? '').toString().trim(),
      tlsSha256: formatTlsPin((json['tlsSha256'] ?? json['pin'] ?? '').toString()),
      roomId: (json['roomId'] ?? json['room'] ?? 'default').toString().trim().isEmpty
          ? 'default'
          : (json['roomId'] ?? json['room'] ?? 'default').toString().trim(),
      botName: bot.isEmpty ? 'AI 伙伴' : bot,
      botUin: (json['botUin'] ?? json['bot_uin'] ?? '100000001').toString(),
      userName: (json['userName'] ?? json['user_name'] ?? '我').toString().trim().isEmpty
          ? '我'
          : (json['userName'] ?? json['user_name'] ?? '我').toString().trim(),
      userUin: (json['userUin'] ?? json['user_uin'] ?? '200000001').toString(),
      lastReadSeqId: (json['lastReadSeqId'] as num?)?.toInt() ?? 0,
      quickActions: QuickAction.parseList(json['quickActions']),
    );
  }

  String toPairingUri({bool legacyScheme = false}) {
    final compact = <String, dynamic>{
      'v': 2,
      'name': botName,
      'http': httpBaseUrl,
      'ws': wsUrl,
      'token': accessToken,
      'pin': formatTlsPin(tlsSha256),
      'user_name': userName,
      'user_uin': userUin,
      'bot_uin': botUin,
      if (cleanRoomId != 'default') 'room': cleanRoomId,
    };
    final b64 = base64Url.encode(utf8.encode(jsonEncode(compact)));
    final scheme = legacyScheme ? 'yeling' : 'astrchat';
    return '$scheme://pair?d=$b64';
  }

  static bool looksLikePairingInput(String raw) {
    final trimmed = raw.trim();
    return trimmed.startsWith('astrchat://') ||
        trimmed.startsWith('yeling://') ||
        trimmed.startsWith('yelingchat://') ||
        trimmed.startsWith('{');
  }

  /// Parse `astrchat://pair?d=...`, legacy `yeling://pair?d=...`, or compact pairing JSON.
  static ServerProfile? tryParsePairing(String rawInput, {String? id}) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    Map<String, dynamic>? payload;
    try {
      if (trimmed.startsWith('astrchat://') ||
          trimmed.startsWith('yeling://') ||
          trimmed.startsWith('yelingchat://')) {
        final uri = Uri.parse(trimmed);
        final encoded = uri.queryParameters['d'];
        if (encoded == null || encoded.isEmpty) return null;
        final normalized = base64Url.normalize(encoded);
        final decoded = utf8.decode(base64Url.decode(normalized));
        final parsed = jsonDecode(decoded);
        if (parsed is Map<String, dynamic>) payload = parsed;
      } else if (trimmed.startsWith('{')) {
        final parsed = jsonDecode(trimmed);
        if (parsed is Map<String, dynamic>) payload = parsed;
      }
    } catch (_) {
      return null;
    }

    if (payload == null) return null;
    final http = (payload['http'] ?? payload['httpBaseUrl'] ?? '').toString().trim();
    final token = (payload['token'] ?? payload['accessToken'] ?? '').toString().trim();
    if (http.isEmpty || token.isEmpty) return null;

    final botName = (payload['name'] ?? payload['botName'] ?? 'AI 伙伴').toString().trim();
    final userName = (payload['user_name'] ?? payload['userName'] ?? '我').toString().trim();
    final room = (payload['room'] ?? payload['roomId'] ?? 'default').toString().trim();
    return ServerProfile(
      id: id ?? 'prof_${DateTime.now().millisecondsSinceEpoch}',
      name: botName.isEmpty ? 'AI 伙伴' : botName,
      httpBaseUrl: http.replaceAll(RegExp(r'/+$'), ''),
      wsUrl: (payload['ws'] ?? deriveWsUrl(http)).toString().trim(),
      accessToken: token,
      tlsSha256: formatTlsPin((payload['pin'] ?? payload['tlsSha256'] ?? '').toString()),
      roomId: room.isEmpty ? 'default' : room,
      botName: botName.isEmpty ? 'AI 伙伴' : botName,
      botUin: (payload['bot_uin'] ?? '100000001').toString(),
      userName: userName.isEmpty ? '我' : userName,
      userUin: (payload['user_uin'] ?? '200000001').toString(),
    );
  }
}
