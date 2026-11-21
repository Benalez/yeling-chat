import 'dart:convert';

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
    this.botName = '夜绫',
    this.botUin = '100000001',
    this.userName = '主人',
    this.userUin = '200000001',
    this.lastReadSeqId = 0,
  });

  final String id;
  final String name;
  final String httpBaseUrl;
  final String wsUrl;
  final String accessToken;
  final String tlsSha256;
  final String botName;
  final String botUin;
  final String userName;
  final String userUin;
  final int lastReadSeqId;

  String get normalizedPin => normalizeTlsPin(tlsSha256);

  bool get isSecureHttps => httpBaseUrl.trim().toLowerCase().startsWith('https://');

  ServerProfile copyWith({
    String? id,
    String? name,
    String? httpBaseUrl,
    String? wsUrl,
    String? accessToken,
    String? tlsSha256,
    String? botName,
    String? botUin,
    String? userName,
    String? userUin,
    int? lastReadSeqId,
  }) {
    return ServerProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      httpBaseUrl: httpBaseUrl ?? this.httpBaseUrl,
      wsUrl: wsUrl ?? this.wsUrl,
      accessToken: accessToken ?? this.accessToken,
      tlsSha256: tlsSha256 ?? this.tlsSha256,
      botName: botName ?? this.botName,
      botUin: botUin ?? this.botUin,
      userName: userName ?? this.userName,
      userUin: userUin ?? this.userUin,
      lastReadSeqId: lastReadSeqId ?? this.lastReadSeqId,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'httpBaseUrl': httpBaseUrl,
        'wsUrl': wsUrl,
        'accessToken': accessToken,
        'tlsSha256': tlsSha256,
        'botName': botName,
        'botUin': botUin,
        'userName': userName,
        'userUin': userUin,
        'lastReadSeqId': lastReadSeqId,
      };

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    final http = (json['httpBaseUrl'] ?? json['http'] ?? '').toString().trim();
    final ws = (json['wsUrl'] ?? json['ws'] ?? '').toString().trim();
    return ServerProfile(
      id: (json['id'] ?? '').toString().isNotEmpty
          ? json['id'].toString()
          : 'profile_${DateTime.now().millisecondsSinceEpoch}',
      name: (json['name'] ?? json['botName'] ?? '夜绫').toString(),
      httpBaseUrl: http.replaceAll(RegExp(r'/+$'), ''),
      wsUrl: ws.isNotEmpty ? ws : deriveWsUrl(http),
      accessToken: (json['accessToken'] ?? json['token'] ?? '').toString().trim(),
      tlsSha256: formatTlsPin((json['tlsSha256'] ?? json['pin'] ?? '').toString()),
      botName: (json['botName'] ?? json['name'] ?? '夜绫').toString(),
      botUin: (json['botUin'] ?? json['bot_uin'] ?? '100000001').toString(),
      userName: (json['userName'] ?? '主人').toString(),
      userUin: (json['userUin'] ?? json['user_uin'] ?? '200000001').toString(),
      lastReadSeqId: (json['lastReadSeqId'] as num?)?.toInt() ?? 0,
    );
  }

  String toPairingUri() {
    final compact = {
      'v': 1,
      'name': botName,
      'http': httpBaseUrl,
      'ws': wsUrl,
      'token': accessToken,
      'pin': formatTlsPin(tlsSha256),
      'user_uin': userUin,
      'bot_uin': botUin,
    };
    final b64 = base64Url.encode(utf8.encode(jsonEncode(compact)));
    return 'yeling://pair?d=$b64';
  }

  /// Parse `yeling://pair?d=...` URI or raw compact pairing JSON printed by gateway.
  static ServerProfile? tryParsePairing(String rawInput, {String? id}) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    Map<String, dynamic>? payload;
    try {
      if (trimmed.startsWith('yeling://')) {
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

    final botName = (payload['name'] ?? '夜绫').toString().trim();
    return ServerProfile(
      id: id ?? 'prof_${DateTime.now().millisecondsSinceEpoch}',
      name: botName.isEmpty ? '夜绫' : botName,
      httpBaseUrl: http.replaceAll(RegExp(r'/+$'), ''),
      wsUrl: (payload['ws'] ?? deriveWsUrl(http)).toString().trim(),
      accessToken: token,
      tlsSha256: formatTlsPin((payload['pin'] ?? payload['tlsSha256'] ?? '').toString()),
      botName: botName.isEmpty ? '夜绫' : botName,
      botUin: (payload['bot_uin'] ?? '100000001').toString(),
      userUin: (payload['user_uin'] ?? '200000001').toString(),
    );
  }
}
