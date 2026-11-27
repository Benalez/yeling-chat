import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:astrchat_notifier/astrchat_notifier.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/chat_message.dart';
import '../models/custom_sticker.dart';
import '../models/push_settings.dart';
import '../models/quick_action.dart';
import '../models/server_profile.dart';
import 'local_store.dart';
import 'notification_service.dart';
import 'pinned_http_client.dart';
import 'sticker_intent.dart';
import 'xiaomi_health_service.dart';

class GatewayCheckResult {
  const GatewayCheckResult({
    required this.ok,
    required this.onebotConnected,
    this.botName = '',
    this.userName = '',
    this.tlsSha256 = '',
    this.pushConfigured = false,
    this.bridgeConnected = false,
    this.gatewayMode = '',
    this.quickActions = const [],
    this.error = '',
  });

  final bool ok;
  final bool onebotConnected;
  final String botName;
  final String userName;
  final String tlsSha256;
  final bool pushConfigured;
  final bool bridgeConnected;
  final String gatewayMode;
  final List<QuickAction> quickActions;
  final String error;
}

class GatewayClient extends ChangeNotifier {
  GatewayClient({required this.store, this.onProfileSynced}) {
    if (_isIos) {
      AstrchatNotifier.setOnBackgroundExpiring(_handleBackgroundExpiring);
    }
  }

  final LocalStore store;
  final Future<void> Function(ServerProfile updated)? onProfileSynced;
  final _uuid = const Uuid();

  ServerProfile? _profile;
  HttpClient? _rawClient;
  http.Client? _httpClient;
  WebSocketChannel? _ws;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  Timer? _typingTimer;
  Timer? _resumingTimer;

  bool _disposed = false;
  bool _manualDisconnect = false;
  bool _isForeground = true;
  bool _pausedInBackground = false;
  DateTime? _lastWsActivityAt;
  DateTime? _backgroundedAt;
  int _reconnectAttempt = 0;
  int _demoSeqCounter = 0;
  int _demoReplyIndex = 0;
  PushSettings _demoPushSettings = const PushSettings();
  Map<String, dynamic> _demoHealth = {
    'recorded_at': '演示数据 · 今天',
    'source': 'mi_band_demo',
    'steps': 8240,
    'resting_bpm': 64,
    'latest_bpm': 74,
    'sleep_hours': 7.5,
    'blood_oxygen': 98,
    'stress': 34,
  };

  bool get isDemoMode => _profile?.isDemo == true;
  bool get _isIos => !kIsWeb && Platform.isIOS;
  bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  final List<ChatMessage> _messages = [];
  final Map<int, ChatMessage> _byOnebotId = {};
  final Set<int> _seenSeqIds = {};
  final List<CustomSticker> _customStickers = [];
  final List<String> _stickerCategories = [];
  final Map<String, List<String>> _messageReactions = {};
  final List<Timer> _proactiveTimers = [];
  final StreamController<String> _pokeController = StreamController.broadcast();

  bool wsConnected = false;
  bool isResuming = false;
  bool onebotConnected = false;
  bool bridgeConnected = false;
  bool pushConfigured = false;
  String gatewayMode = '';
  bool isTyping = false;
  int latestSeqId = 0;
  int lastReadSeqId = 0;
  String? connectionError;
  Uint8List? botAvatarBytes;
  Uint8List? userAvatarBytes;
  String _botAvatarVersion = '';
  String _userAvatarVersion = '';

  ServerProfile? get profile => _profile;
  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<CustomSticker> get customStickers => List.unmodifiable(_customStickers);
  List<String> get stickerCategories {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in _stickerCategories) {
      final clean = raw.trim();
      if (clean.isNotEmpty && clean != '全部' && clean != '默认' && clean != '未分类' && seen.add(clean)) {
        out.add(clean);
      }
    }
    for (final s in _customStickers) {
      final clean = s.category.trim();
      if (clean.isNotEmpty && clean != '全部' && clean != '默认' && clean != '未分类' && seen.add(clean)) {
        out.add(clean);
      }
    }
    return List.unmodifiable(out);
  }
  Stream<String> get onPoke => _pokeController.stream;

  ChatMessage? findByOnebotId(int? id) => id == null ? null : _byOnebotId[id];

  List<String> reactionsFor(ChatMessage msg) =>
      List.unmodifiable(_messageReactions[msg.stableKey] ?? const []);

  void toggleReaction(ChatMessage msg, String emoji) {
    final key = msg.stableKey;
    final list = List<String>.from(_messageReactions[key] ?? const []);
    if (list.contains(emoji)) {
      list.remove(emoji);
    } else {
      list.add(emoji);
    }
    if (list.isEmpty) {
      _messageReactions.remove(key);
    } else {
      _messageReactions[key] = list;
    }
    notifyListeners();
  }

  void deleteLocalMessage(ChatMessage msg) {
    _messages.removeWhere((m) => m.stableKey == msg.stableKey);
    if (msg.onebotMsgId > 0) {
      _byOnebotId.remove(msg.onebotMsgId);
    }
    _messageReactions.remove(msg.stableKey);
    notifyListeners();
  }

  static Future<GatewayCheckResult> probeProfile(ServerProfile prof) async {
    final host = Uri.tryParse(prof.httpBaseUrl)?.host;
    final raw = createPinnedHttpClient(expectedPin: prof.tlsSha256, allowedHost: host);
    final client = IOClient(raw);
    final headers = <String, String>{
      'Authorization': 'Bearer ${prof.accessToken}',
      if (prof.cleanRoomId != 'default') 'X-Room-ID': prof.cleanRoomId,
    };
    try {
      final healthRes = await client.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/health'),
        headers: prof.cleanRoomId != 'default' ? {'X-Room-ID': prof.cleanRoomId} : null,
      );
      if (healthRes.statusCode != 200) {
        return GatewayCheckResult(
          ok: false,
          onebotConnected: false,
          error: 'HTTP ${healthRes.statusCode}',
        );
      }
      final profRes = await client.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/profile'),
        headers: headers,
      );
      if (profRes.statusCode == 401) {
        return const GatewayCheckResult(
          ok: false,
          onebotConnected: false,
          error: 'Access Token 验证失败 (401)',
        );
      }
      if (profRes.statusCode != 200) {
        return GatewayCheckResult(
          ok: false,
          onebotConnected: false,
          error: 'Profile API ${profRes.statusCode}',
        );
      }
      final body = jsonDecode(profRes.body) as Map<String, dynamic>;
      return GatewayCheckResult(
        ok: true,
        onebotConnected: body['onebot_connected'] == true,
        bridgeConnected: body['bridge_connected'] == true,
        botName: (body['bot_name'] ?? 'AI 伙伴').toString(),
        userName: (body['user_name'] ?? '我').toString(),
        tlsSha256: (body['tls_sha256'] ?? '').toString(),
        pushConfigured: body['push_configured'] == true,
        gatewayMode: (body['gateway_mode'] ?? '').toString(),
        quickActions: QuickAction.parseList(body['quick_actions']),
      );
    } catch (e) {
      return GatewayCheckResult(ok: false, onebotConnected: false, error: '$e');
    } finally {
      client.close();
      raw.close(force: true);
    }
  }

  Future<void> activateProfile(ServerProfile profile) async {
    await disconnect();
    _profile = profile;
    _manualDisconnect = false;
    _isForeground = true;
    _pausedInBackground = false;
    _reconnectAttempt = 0;
    connectionError = null;
    botAvatarBytes = null;
    userAvatarBytes = null;
    _botAvatarVersion = store.loadAvatarVersion(profile.id, 'bot');
    _userAvatarVersion = store.loadAvatarVersion(profile.id, 'user');
    _messages.clear();
    _byOnebotId.clear();
    _seenSeqIds.clear();
    latestSeqId = await store.getMaxSeqId(profile.id);
    lastReadSeqId = profile.lastReadSeqId;

    await _loadCachedAvatars(profile.id);
    _customStickers
      ..clear()
      ..addAll(store.loadCustomStickers());
    _stickerCategories
      ..clear()
      ..addAll(store.loadStickerCategories());
    final cached = await store.loadMessages(profile.id, limit: 250);
    for (final msg in cached) {
      _insertLocalMessage(msg, persist: false);
    }

    if (profile.isDemo) {
      wsConnected = true;
      onebotConnected = true;
      bridgeConnected = true;
      pushConfigured = _demoPushSettings.isConfigured;
      gatewayMode = 'demo-local';
      connectionError = null;
      if (_messages.isEmpty) {
        await _seedDemoMessages(profile);
      }
      _demoSeqCounter = latestSeqId > 0 ? latestSeqId : _messages.length;
      lastReadSeqId = latestSeqId;
      notifyListeners();
      return;
    }

    notifyListeners();

    await _connectAndSync();
  }

  Future<void> _seedDemoMessages(ServerProfile prof) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final seeded = <ChatMessage>[
      ChatMessage(
        seqId: 1,
        onebotMsgId: 100001,
        direction: 'bot',
        senderUin: prof.botUin,
        receiverUin: prof.userUin,
        senderName: prof.botName,
        segments: const [
          MessageSegment(
            type: 'text',
            text: '欢迎进入 AstrChat 本地体验模式 ✨\n无需先配对网关，你现在就能直接观察完整聊天 UI、主题配色、头像、快捷指令与设置页。',
          ),
        ],
        plainText: '欢迎进入 AstrChat 本地体验模式 ✨\n无需先配对网关，你现在就能直接观察完整聊天 UI、主题配色、头像、快捷指令与设置页。',
        createdAt: now - 420,
      ),
      ChatMessage(
        seqId: 2,
        onebotMsgId: 100002,
        direction: 'bot',
        senderUin: prof.botUin,
        receiverUin: prof.userUin,
        senderName: prof.botName,
        segments: const [
          MessageSegment(
            type: 'text',
            text: '你可以直接给我发文字、点底部 + 号发图/文件或快捷指令、点左下角麦克风录本地语音试听，或者右滑任意气泡引用回复～',
          ),
        ],
        plainText: '你可以直接给我发文字、点底部 + 号发图/文件或快捷指令、点左下角麦克风录本地语音试听，或者右滑任意气泡引用回复～',
        createdAt: now - 405,
      ),
      ChatMessage(
        seqId: 3,
        onebotMsgId: 100003,
        direction: 'user',
        senderUin: prof.userUin,
        receiverUin: prof.botUin,
        senderName: prof.userName,
        segments: const [
          MessageSegment(type: 'text', text: '先看看引用回复、时间分组和气泡配色效果怎么样'),
        ],
        plainText: '先看看引用回复、时间分组和气泡配色效果怎么样',
        createdAt: now - 60,
      ),
      ChatMessage(
        seqId: 4,
        onebotMsgId: 100004,
        direction: 'bot',
        senderUin: prof.botUin,
        receiverUin: prof.userUin,
        senderName: prof.botName,
        replyToMsgId: 100003,
        segments: const [
          MessageSegment(type: 'reply', replyId: 100003),
          MessageSegment(
            type: 'text',
            text: '就像这样！点击上面的引用条会自动跳转高亮原消息；双击我的头像还能「戳一戳」，点右上角设置图标可以实时切换主题色和头像～',
          ),
        ],
        plainText: '就像这样！点击上面的引用条会自动跳转高亮原消息；双击我的头像还能「戳一戳」，点右上角设置图标可以实时切换主题色和头像～',
        createdAt: now - 45,
      ),
      ChatMessage(
        seqId: 5,
        onebotMsgId: 100005,
        direction: 'system',
        senderUin: '0',
        receiverUin: prof.userUin,
        senderName: '系统',
        segments: const [
          MessageSegment(
            type: 'text',
            text: '当前为本地体验模式，消息与媒体仅缓存在本机。随时可点顶部「去配对连接」接入真实网关。',
          ),
        ],
        plainText: '当前为本地体验模式，消息与媒体仅缓存在本机。随时可点顶部「去配对连接」接入真实网关。',
        createdAt: now - 35,
      ),
    ];
    for (final msg in seeded) {
      _insertLocalMessage(msg, persist: false);
    }
    await store.upsertMessages(prof.id, seeded);
    _demoSeqCounter = 5;
  }

  Future<void> resetDemoConversation() async {
    final prof = _profile;
    if (prof == null || !prof.isDemo) return;
    await store.deleteProfileData(prof.id);
    _messages.clear();
    _byOnebotId.clear();
    _seenSeqIds.clear();
    latestSeqId = 0;
    lastReadSeqId = 0;
    _demoSeqCounter = 0;
    _demoReplyIndex = 0;
    await _seedDemoMessages(prof);
    lastReadSeqId = latestSeqId;
    notifyListeners();
  }

  Future<void> _loadCachedAvatars(String profileId) async {
    for (final role in ['bot', 'user']) {
      try {
        final f = await store.avatarFile(profileId, role);
        if (await f.exists()) {
          final bytes = await f.readAsBytes();
          if (bytes.isNotEmpty) {
            if (role == 'bot') {
              botAvatarBytes = bytes;
            } else {
              userAvatarBytes = bytes;
            }
          }
        }
      } catch (_) {}
    }
  }

  Future<void> disconnect() async {
    _manualDisconnect = true;
    _pausedInBackground = false;
    _backgroundedAt = null;
    _lastWsActivityAt = null;
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    _typingTimer?.cancel();
    _resumingTimer?.cancel();
    if (_isIos) {
      unawaited(AstrchatNotifier.endBackgroundKeepAlive());
    }
    await _closeWsSilently();
    _resetHttpClient();
    wsConnected = false;
    isResuming = false;
    isTyping = false;
    notifyListeners();
  }

  void _resetHttpClient() {
    _httpClient?.close();
    _httpClient = null;
    _rawClient?.close(force: true);
    _rawClient = null;
  }

  Future<void> _closeWsSilently() async {
    final sub = _wsSub;
    _wsSub = null;
    final ws = _ws;
    _ws = null;
    await sub?.cancel();
    try {
      await ws?.sink.close();
    } catch (_) {}
  }

  bool get _iosKeepAliveActive => _isIos && NotificationService.instance.iosPersistentKeepAlive;
  bool get _androidKeepAliveActive =>
      _isAndroid && NotificationService.instance.androidBackgroundKeepAlive;

  void _sendPresenceFrame(bool foreground) {
    final ws = _ws;
    if (ws == null) return;
    try {
      ws.sink.add(
        jsonEncode({
          'type': 'presence',
          'foreground': foreground,
          'bg_keepalive': _iosKeepAliveActive,
        }),
      );
    } catch (_) {}
  }

  /// Immediately syncs iOS background keep-alive mode to the active gateway socket.
  void syncBackgroundKeepAliveState() {
    if (_disposed || isDemoMode) return;
    _sendPresenceFrame(_isForeground);
    _restartPingTimer();
  }

  void _restartPingTimer() {
    _pingTimer?.cancel();
    if (_disposed || _ws == null || _pausedInBackground) return;
    // Relax background heartbeat to 45s when persistent iOS keep-alive is active
    // to minimize 5G/Wi-Fi radio wakeups while staying well under Cloudflare's idle limit.
    final intervalSec = (!_isForeground && _iosKeepAliveActive) ? 45 : 18;
    _pingTimer = Timer.periodic(Duration(seconds: intervalSec), (_) {
      try {
        _ws?.sink.add(jsonEncode({'type': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch}));
      } catch (_) {}
    });
  }

  void _handleBackgroundExpiring() {
    if (_disposed || _isForeground || isDemoMode) return;
    if (_iosKeepAliveActive) return;
    // iOS is about to suspend our process after the ~25-30s official background grace window.
    // Close the WebSocket cleanly before suspension so there is never a stale zombie socket on resume.
    _pausedInBackground = true;
    _sendPresenceFrame(false);
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    unawaited(_closeWsSilently());
    if (wsConnected) {
      wsConnected = false;
      notifyListeners();
    }
  }

  /// Syncs mobile/desktop foreground state:
  /// - Sends `presence` so the gateway routes remote pushes (Bark/ntfy/Webhook) while backgrounded.
  /// - On iOS, keeps the WebSocket alive during the official ~25-30s `beginBackgroundTask` grace window
  ///   instead of disconnecting immediately on swipe/control-center, so short app switches never drop
  ///   and delayed proactive tests / immediate replies can fire native iOS notifications.
  /// - Only tears down WS right before iOS freezes the app (`onBackgroundExpiring`), and refreshes
  ///   stale sockets cleanly on resume.
  Future<void> setAppForeground(bool foreground, {bool isInactiveOnly = false}) async {
    _isForeground = foreground;
    if (foreground) {
      final wasPaused = _pausedInBackground;
      final bgAt = _backgroundedAt;
      _backgroundedAt = null;
      _pausedInBackground = false;
      if (_isIos) {
        unawaited(AstrchatNotifier.endBackgroundKeepAlive());
      }
      if (isDemoMode) return;

      final bgSec = bgAt == null ? 0 : DateTime.now().difference(bgAt).inSeconds;
      final staleSec = _lastWsActivityAt == null
          ? 0
          : DateTime.now().difference(_lastWsActivityAt!).inSeconds;
      final keptAliveCleanly =
          _iosKeepAliveActive && !wasPaused && _ws != null && wsConnected && staleSec < 75;
      final needsFreshReconnect = !keptAliveCleanly &&
          (wasPaused || _ws == null || !wsConnected || bgSec >= 15 || staleSec >= 25);

      if (needsFreshReconnect && !_disposed && _profile != null && !_manualDisconnect) {
        isResuming = true;
        _resumingTimer?.cancel();
        _resumingTimer = Timer(const Duration(seconds: 3), () {
          if (!_disposed && isResuming) {
            isResuming = false;
            notifyListeners();
          }
        });
        notifyListeners();
        _pingTimer?.cancel();
        _reconnectTimer?.cancel();
        await _closeWsSilently();
        // Recreate HttpClient after iOS background suspension so keep-alive sockets do not hang.
        if (_isIos && (wasPaused || bgSec >= 15)) {
          _resetHttpClient();
        }
        _ensureHttpClient();
        _reconnectAttempt = 0;
        _openWebSocket();
      } else {
        _sendPresenceFrame(true);
        _restartPingTimer();
      }
      await syncMessages();
      return;
    }

    if (isDemoMode) return;
    _sendPresenceFrame(false);
    if (isInactiveOnly) {
      // Transient system overlays (Control Center, Notification Center, FaceID, photo picker):
      // never tear down WebSocket.
      return;
    }

    _backgroundedAt ??= DateTime.now();
    _restartPingTimer();
    if (_isIos || _androidKeepAliveActive) {
      unawaited(AstrchatNotifier.beginBackgroundKeepAlive());
    }
  }

  void _ensureHttpClient() {
    final prof = _profile;
    if (prof == null || _httpClient != null) return;
    final host = Uri.tryParse(prof.httpBaseUrl)?.host;
    _rawClient = createPinnedHttpClient(expectedPin: prof.tlsSha256, allowedHost: host);
    _httpClient = IOClient(_rawClient!);
  }

  Map<String, String> get _authHeaders => {
        'Authorization': 'Bearer ${_profile?.accessToken ?? ''}',
        if ((_profile?.cleanRoomId ?? 'default') != 'default')
          'X-Room-ID': _profile!.cleanRoomId,
      };

  Future<void> _connectAndSync() async {
    if (_disposed || _profile == null || _manualDisconnect) return;
    _ensureHttpClient();
    if (_androidKeepAliveActive) {
      unawaited(AstrchatNotifier.beginBackgroundKeepAlive());
    }
    await syncMessages();
    await syncStickers();
    _openWebSocket();
  }

  void _openWebSocket() {
    final prof = _profile;
    if (_disposed || prof == null || _manualDisconnect || _pausedInBackground) return;
    _ensureHttpClient();

    try {
      final rawWsUri = Uri.parse(prof.wsUrl);
      final wsUri = rawWsUri.replace(
        queryParameters: {
          ...rawWsUri.queryParameters,
          'foreground': _isForeground ? '1' : '0',
          if (_iosKeepAliveActive) 'bg_keepalive': '1',
          if (prof.cleanRoomId != 'default') 'room': prof.cleanRoomId,
        },
      );
      final channel = IOWebSocketChannel.connect(
        wsUri,
        headers: _authHeaders,
        customClient: _rawClient,
        pingInterval: const Duration(seconds: 35),
      );
      _ws = channel;
      _wsSub = channel.stream.listen(
        _handleWsMessage,
        onError: (err) {
          if (_ws != channel) return;
          wsConnected = false;
          connectionError = '连接异常: $err';
          notifyListeners();
          _scheduleReconnect();
        },
        onDone: () {
          if (_ws != channel) return;
          wsConnected = false;
          notifyListeners();
          _scheduleReconnect();
        },
      );
      _restartPingTimer();
    } catch (e) {
      wsConnected = false;
      connectionError = '$e';
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || _manualDisconnect || _pausedInBackground || _profile == null) return;
    if (_reconnectTimer?.isActive == true) return;
    final secs = (_reconnectAttempt < 4) ? (1 << _reconnectAttempt) : 12;
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: secs), () async {
      if (_disposed || _manualDisconnect || _pausedInBackground) return;
      await syncMessages();
      _openWebSocket();
    });
  }

  void _handleWsMessage(dynamic raw) {
    if (raw is! String) return;
    try {
      final frame = jsonDecode(raw) as Map<String, dynamic>;
      _lastWsActivityAt = DateTime.now();
      final type = (frame['type'] ?? '').toString().toLowerCase();
      final data = frame['data'];
      if (type == 'hello' && data is Map<String, dynamic>) {
        wsConnected = true;
        isResuming = false;
        _resumingTimer?.cancel();
        _reconnectAttempt = 0;
        if (!_isForeground) {
          _sendPresenceFrame(false);
        }
        connectionError = null;
        _applyRemoteProfileMeta(data);
        _syncAvatarsFromPayload(data);
        final serverSeq = (data['latest_seq_id'] as num?)?.toInt() ?? 0;
        if (serverSeq > latestSeqId) {
          syncMessages();
        } else if (serverSeq > 0 && latestSeqId > 0 && serverSeq < latestSeqId) {
          unawaited(_recoverFromServerSeqReset());
        }
        unawaited(XiaomiHealthService.instance.autoSyncIfDue(reportHealth));
        notifyListeners();
      } else if (type == 'profile_updated' && data is Map<String, dynamic>) {
        _applyRemoteProfileMeta(data);
        _syncAvatarsFromPayload(data);
        notifyListeners();
      } else if (type == 'stickers_updated' && data is Map<String, dynamic>) {
        _mergeRemoteStickersPayload(data);
      } else if (type == 'status' && data is Map<String, dynamic>) {
        onebotConnected = data['onebot_connected'] == true;
        if (data.containsKey('bridge_connected')) {
          bridgeConnected = data['bridge_connected'] == true;
        }
        notifyListeners();
      } else if (type == 'typing' && data is Map<String, dynamic>) {
        final active = data['typing'] == true;
        final ttl = (data['ttl_seconds'] as num?)?.toInt() ?? 6;
        _setTyping(active, ttlSeconds: ttl);
      } else if (type == 'message' && data is Map<String, dynamic>) {
        final msg = ChatMessage.fromGatewayJson(data);
        final isProactive = frame['proactive'] == true;
        if (!msg.isUser) {
          _setTyping(false);
        }
        _insertLocalMessage(msg, persist: true);
        if (!msg.isUser) {
          if (_isForeground && msg.seqId > lastReadSeqId) {
            markRead(msg.seqId);
          }
          // On Android: deliver local vibrating lock-screen notification (Calypso sound) regardless
          // of whether iOS Bark is configured on the shared gateway room.
          // On iOS: when Persistent Keep-Alive is ON -> deliver local + send `local_notified` to cancel Bark.
          // When iOS Keep-Alive is OFF -> let Bark handle background pushes if configured.
          final keepAliveHandlesBg =
              !_isForeground && (_iosKeepAliveActive || _androidKeepAliveActive);
          final remoteHandlesMobileBg =
              !_isForeground && pushConfigured && !isDemoMode && _isIos && !_iosKeepAliveActive;
          if ((_isForeground && isProactive) ||
              keepAliveHandlesBg ||
              (!_isForeground && !remoteHandlesMobileBg)) {
            unawaited(
              NotificationService.instance
                  .showNotification(
                    title: msg.senderName.isNotEmpty ? msg.senderName : (_profile?.botName ?? 'AstrChat'),
                    body: msg.quotePreview,
                    isProactive: isProactive,
                    emitInAppBanner: _isForeground && isProactive,
                  )
                  .then((shown) {
                    if (shown && !_isForeground && _isIos && msg.seqId > 0 && !isDemoMode) {
                      try {
                        _ws?.sink.add(jsonEncode({'type': 'local_notified', 'seq_id': msg.seqId}));
                      } catch (_) {}
                    }
                  }),
            );
          }
        }
        notifyListeners();
      } else if (type == 'ack' && data is Map<String, dynamic>) {
        final clientMsgId = data['client_msg_id']?.toString();
        final seqId = (data['seq_id'] as num?)?.toInt() ?? 0;
        final obId = (data['onebot_msg_id'] as num?)?.toInt() ?? 0;
        if (clientMsgId != null && clientMsgId.isNotEmpty) {
          final idx = _messages.indexWhere((m) => m.clientMsgId == clientMsgId);
          if (idx != -1 && seqId > 0) {
            final updated = _messages[idx].copyWith(
              seqId: seqId,
              onebotMsgId: obId,
              sendStatus: MessageSendStatus.sent,
            );
            _replaceAt(idx, updated, persist: true);
            notifyListeners();
          }
        }
      } else if (type == 'poke' && data is Map<String, dynamic>) {
        final sender = (data['sender_name'] ?? _profile?.botName ?? 'AI 伙伴').toString();
        _pokeController.add('$sender 戳了戳你');
        final remoteHandlesMobileBg =
            !_isForeground && pushConfigured && !isDemoMode && _isIos && !_iosKeepAliveActive;
        if (!_isForeground && (_iosKeepAliveActive || _androidKeepAliveActive || !remoteHandlesMobileBg)) {
          unawaited(
            NotificationService.instance.showNotification(
              title: sender,
              body: '$sender 戳了戳你',
            ),
          );
        }
        _insertLocalMessage(
          ChatMessage(
            seqId: 0,
            onebotMsgId: 0,
            direction: 'system',
            senderUin: '0',
            receiverUin: _profile?.userUin ?? '200000001',
            senderName: '系统',
            segments: [MessageSegment(type: 'text', text: '$sender 戳了戳你')],
            plainText: '$sender 戳了戳你',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ),
          persist: false,
        );
        notifyListeners();
      }
    } catch (_) {}
  }

  void _setTyping(bool active, {int ttlSeconds = 6}) {
    _typingTimer?.cancel();
    isTyping = active;
    if (active) {
      _typingTimer = Timer(Duration(seconds: ttlSeconds), () {
        isTyping = false;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> syncMessages() async {
    final prof = _profile;
    final client = _httpClient;
    if (prof == null || prof.isDemo || client == null) return;
    final startSeq = latestSeqId;
    final newlySyncedBotMsgs = <ChatMessage>[];
    try {
      var cursor = latestSeqId;
      var hasMore = true;
      var guard = 0;
      while (hasMore && guard < 20) {
        guard++;
        final res = await client.get(
          Uri.parse('${prof.httpBaseUrl}/api/v1/messages/sync?after_seq=$cursor&limit=200'),
          headers: _authHeaders,
        );
        if (res.statusCode != 200) break;
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final rawList = body['messages'] as List<dynamic>? ?? const [];
        final parsed = rawList.whereType<Map<String, dynamic>>().map(ChatMessage.fromGatewayJson).toList();
        if (parsed.isNotEmpty) {
          for (final msg in parsed) {
            if (!msg.isUser && msg.seqId > startSeq && !_seenSeqIds.contains(msg.seqId)) {
              newlySyncedBotMsgs.add(msg);
            }
            _insertLocalMessage(msg, persist: false);
            if (msg.seqId > cursor) cursor = msg.seqId;
          }
          await store.upsertMessages(prof.id, parsed);
        }
        final serverLatest = (body['latest_seq_id'] as num?)?.toInt() ?? cursor;
        if (serverLatest > latestSeqId) latestSeqId = serverLatest;
        hasMore = body['has_more'] == true && parsed.isNotEmpty;
      }
      if (_isForeground && _messages.isNotEmpty && latestSeqId > lastReadSeqId) {
        await markRead(latestSeqId);
      }
      if (!_isForeground && startSeq > 0 && newlySyncedBotMsgs.isNotEmpty) {
        final remoteHandlesMobileBg =
            pushConfigured && !isDemoMode && _isIos && !_iosKeepAliveActive;
        if (_androidKeepAliveActive || _iosKeepAliveActive || !remoteHandlesMobileBg) {
          final latestBot = newlySyncedBotMsgs.last;
          unawaited(
            NotificationService.instance
                .showNotification(
                  title: latestBot.senderName.isNotEmpty ? latestBot.senderName : prof.botName,
                  body: latestBot.quotePreview,
                )
                .then((shown) {
                  if (shown && _isIos && latestBot.seqId > 0 && !isDemoMode) {
                    try {
                      _ws?.sink.add(
                        jsonEncode({'type': 'local_notified', 'seq_id': latestBot.seqId}),
                      );
                    } catch (_) {}
                  }
                }),
          );
        }
      }
      notifyListeners();
    } catch (e) {
      connectionError = '$e';
      notifyListeners();
    }
  }

  Future<bool> loadOlderHistory() async {
    final prof = _profile;
    final client = _httpClient;
    if (prof == null || prof.isDemo || client == null) return false;
    final firstSeq = _messages.where((m) => m.seqId > 0).map((m) => m.seqId).fold<int?>(
          null,
          (prev, s) => prev == null || s < prev ? s : prev,
        );
    final url = firstSeq == null
        ? '${prof.httpBaseUrl}/api/v1/messages/history?limit=50'
        : '${prof.httpBaseUrl}/api/v1/messages/history?before_seq=$firstSeq&limit=50';
    final res = await client.get(Uri.parse(url), headers: _authHeaders);
    if (res.statusCode != 200) return false;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final rawList = body['messages'] as List<dynamic>? ?? const [];
    final parsed = rawList.whereType<Map<String, dynamic>>().map(ChatMessage.fromGatewayJson).toList();
    if (parsed.isEmpty) return false;
    for (final msg in parsed) {
      _insertLocalMessage(msg, persist: false);
    }
    await store.upsertMessages(prof.id, parsed);
    notifyListeners();
    return true;
  }

  /// Recovers cleanly if the user switched an existing profile to a fresh gateway
  /// whose `seq_id` starts lower than the local cached `latestSeqId`.
  Future<void> _recoverFromServerSeqReset() async {
    final prof = _profile;
    final client = _httpClient;
    if (prof == null || prof.isDemo || client == null) return;
    try {
      final res = await client.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/messages/history?limit=50'),
        headers: _authHeaders,
      );
      if (res.statusCode != 200) return;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final rawList = body['messages'] as List<dynamic>? ?? const [];
      final parsed = rawList
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromGatewayJson)
          .toList();
      if (parsed.isEmpty) return;

      final newestLocalTs = _messages.fold<int>(0, (m, e) => e.createdAt > m ? e.createdAt : m);
      final hasNewerRemote = parsed.any((m) => m.createdAt > newestLocalTs);
      if (!hasNewerRemote) return;

      // Replace local cache for this profile with the new server's authoritative timeline.
      await store.deleteProfileData(prof.id);
      _messages.clear();
      _byOnebotId.clear();
      _seenSeqIds.clear();
      latestSeqId = 0;
      for (final msg in parsed) {
        _insertLocalMessage(msg, persist: false);
      }
      await store.upsertMessages(prof.id, parsed);
      final serverLatest = (body['latest_seq_id'] as num?)?.toInt() ?? latestSeqId;
      latestSeqId = serverLatest;
      if (latestSeqId > 0) {
        await markRead(latestSeqId);
      }
      notifyListeners();
    } catch (_) {}
  }

  void _insertLocalMessage(ChatMessage msg, {required bool persist}) {
    final prof = _profile;
    if (msg.clientMsgId != null && msg.clientMsgId!.isNotEmpty) {
      final existingIdx = _messages.indexWhere((m) => m.clientMsgId == msg.clientMsgId);
      if (existingIdx != -1) {
        _replaceAt(existingIdx, msg, persist: persist);
        return;
      }
    }
    if (msg.seqId > 0 && _seenSeqIds.contains(msg.seqId)) {
      return;
    }
    if (msg.seqId > 0) {
      _seenSeqIds.add(msg.seqId);
      if (msg.seqId > latestSeqId) latestSeqId = msg.seqId;
    }
    if (msg.onebotMsgId > 0) {
      _byOnebotId[msg.onebotMsgId] = msg;
    }
    _messages.add(msg);
    _messages.sort((a, b) {
      if (a.seqId > 0 && b.seqId > 0) return a.seqId.compareTo(b.seqId);
      if (a.seqId > 0 && b.seqId == 0) return -1;
      if (a.seqId == 0 && b.seqId > 0) return 1;
      return a.createdAt.compareTo(b.createdAt);
    });
    if (persist && prof != null && msg.seqId > 0) {
      store.upsertMessages(prof.id, [msg]);
    }
  }

  void _replaceAt(int idx, ChatMessage updated, {required bool persist}) {
    _messages[idx] = updated;
    if (updated.seqId > 0) {
      _seenSeqIds.add(updated.seqId);
      if (updated.seqId > latestSeqId) latestSeqId = updated.seqId;
    }
    if (updated.onebotMsgId > 0) {
      _byOnebotId[updated.onebotMsgId] = updated;
    }
    if (persist && _profile != null) {
      store.upsertMessages(_profile!.id, [updated]);
    }
  }

  Future<void> sendSegments(
    List<MessageSegment> segments, {
    int? replyToMsgId,
    String? retryClientMsgId,
  }) async {
    final prof = _profile;
    if (prof == null || segments.isEmpty) return;

    final cid = retryClientMsgId ?? _uuid.v4();
    final plain = segments.where((s) => s.type == 'text').map((s) => s.text).join();

    if (prof.isDemo) {
      final seqId = ++_demoSeqCounter;
      final obId = 100000 + seqId;
      final userMsg = ChatMessage(
        seqId: seqId,
        onebotMsgId: obId,
        direction: 'user',
        senderUin: prof.userUin,
        receiverUin: prof.botUin,
        senderName: prof.userName,
        segments: segments,
        plainText: plain,
        replyToMsgId: replyToMsgId,
        clientMsgId: cid,
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        sendStatus: MessageSendStatus.sent,
      );
      _insertLocalMessage(userMsg, persist: true);
      lastReadSeqId = latestSeqId;
      notifyListeners();
      unawaited(_scheduleDemoReply(prof, userMsg));
      return;
    }

    _ensureHttpClient();
    final optimistic = ChatMessage(
      seqId: 0,
      onebotMsgId: 0,
      direction: 'user',
      senderUin: prof.userUin,
      receiverUin: prof.botUin,
      senderName: prof.userName,
      segments: segments,
      plainText: plain,
      replyToMsgId: replyToMsgId,
      clientMsgId: cid,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      sendStatus: MessageSendStatus.sending,
    );

    final existingIdx = _messages.indexWhere((m) => m.clientMsgId == cid);
    if (existingIdx != -1) {
      _messages[existingIdx] = optimistic;
    } else {
      _messages.add(optimistic);
    }
    notifyListeners();

    try {
      final res = await _httpClient!.post(
        Uri.parse('${prof.httpBaseUrl}/api/v1/messages/send'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'segments': segments.map((e) => e.toJson()).toList(),
          'reply_to_msg_id': replyToMsgId,
          'client_msg_id': cid,
        }),
      );
      if (res.statusCode != 200) {
        throw Exception('HTTP ${res.statusCode}');
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final savedRaw = body['message'];
      if (savedRaw is Map<String, dynamic>) {
        final saved = ChatMessage.fromGatewayJson(savedRaw);
        _insertLocalMessage(saved, persist: true);
        notifyListeners();
      }
    } catch (e) {
      final idx = _messages.indexWhere((m) => m.clientMsgId == cid);
      if (idx != -1) {
        _messages[idx] = _messages[idx].copyWith(sendStatus: MessageSendStatus.failed);
        notifyListeners();
      }
    }
  }

  Future<void> _scheduleDemoReply(ServerProfile prof, ChatMessage userMsg) async {
    final targetId = prof.id;
    await Future<void>.delayed(const Duration(milliseconds: 280));
    if (_disposed || _profile?.id != targetId || _profile?.isDemo != true) return;
    _setTyping(true, ttlSeconds: 5);

    await Future<void>.delayed(const Duration(milliseconds: 680));
    if (_disposed || _profile?.id != targetId || _profile?.isDemo != true) return;
    _setTyping(false);

    final active = _profile!;
    final replyText = _buildDemoReplyText(active, userMsg);
    final seqId = ++_demoSeqCounter;
    final obId = 100000 + seqId;
    final shouldQuote = userMsg.replyToMsgId != null;
    final botMsg = ChatMessage(
      seqId: seqId,
      onebotMsgId: obId,
      direction: 'bot',
      senderUin: active.botUin,
      receiverUin: active.userUin,
      senderName: active.botName,
      replyToMsgId: shouldQuote ? userMsg.onebotMsgId : null,
      segments: [
        if (shouldQuote) MessageSegment(type: 'reply', replyId: userMsg.onebotMsgId),
        MessageSegment(type: 'text', text: replyText),
      ],
      plainText: replyText,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _insertLocalMessage(botMsg, persist: true);
    lastReadSeqId = latestSeqId;
    notifyListeners();
  }

  String _buildDemoReplyText(ServerProfile prof, ChatMessage userMsg) {
    // Prioritize explicit sticker / face semantic names before falling back to generic image handling!
    for (final seg in userMsg.segments) {
      if (seg.type == 'image') {
        final sName = seg.effectiveStickerName;
        if (sName.isNotEmpty) {
          return _replyForStickerIntent(sName);
        }
      } else if (seg.type == 'face' && seg.faceName.trim().isNotEmpty) {
        return _replyForStickerIntent(seg.faceName.trim());
      }
    }
    final inlineFace = RegExp(r'\[表情:([^\]]+)\]').firstMatch(userMsg.plainText);
    if (inlineFace != null) {
      final faceName = (inlineFace.group(1) ?? '').trim();
      if (faceName.isNotEmpty && userMsg.plainText.trim() == inlineFace.group(0)) {
        return _replyForStickerIntent(faceName);
      }
    }

    final types = userMsg.segments.map((s) => s.type).toSet();
    if (types.contains('image')) {
      final hasGif = userMsg.segments.any((s) => s.type == 'image' && s.isGif);
      return hasGif
          ? '收到你发的 GIF 动图表情啦 ✨ 长按表情包给它起个名字后，AI 会优先读取文字名称来秒懂你的意图哦～'
          : '收到你发的图片啦！点开图片可以全屏缩放预览，长按图片还能直接存为「自定义表情包」并命名哦 ✨';
    }
    if (types.contains('record')) {
      return '收到你的本地语音啦 🎙️ 点击气泡即可直接回放试听；连接真实网关后会自动发送给 AstrBot 进行语音识别与回复。';
    }
    if (types.contains('video') || types.contains('file')) {
      final fileSeg = userMsg.segments.firstWhere(
        (s) => s.type == 'video' || s.type == 'file',
        orElse: () => userMsg.segments.first,
      );
      final name = fileSeg.filename.isNotEmpty ? fileSeg.filename : '附件';
      return '收到你发的「$name」啦！当前处于离线演示模式，媒体文件仅缓存在本机。';
    }

    final text = userMsg.plainText.trim();
    final lower = text.toLowerCase();
    if (lower.startsWith('/help')) {
      return '【本地体验模式 · 快捷指令示例】\n'
          '• /语音 状态 — 查看语音模式示例\n'
          '• /reset — 模拟重置上下文\n'
          '• 在底部 + 号面板点「编辑指令」可自定义快捷按钮\n'
          '• 也可以直接发图片、表情、录音或测试引用回复～';
    }
    if (text.contains('/语音')) {
      return '【演示】语音回复功能已就绪：绑定真实的 Cloudflare 网关 + 家里 AstrBot 桥接后，这里就会收到真实语音气泡！';
    }
    if (lower.startsWith('/reset')) {
      return '【演示】已模拟清空本轮上下文记忆！你可以继续发消息观察多条连续气泡的排版与动画效果～';
    }
    if (userMsg.replyToMsgId != null) {
      final preview = text.length > 26 ? '${text.substring(0, 26)}…' : text;
      return '收到你的引用回复啦！「${preview.isEmpty ? '[媒体消息]' : preview}」——点上方引用条可以直接定位高亮原消息 👍';
    }
    if (text.contains('主题') || text.contains('配色') || text.contains('颜色') || text.contains('深色')) {
      return '点右上角设置图标 ->「界面配色自定义」，可以随时切换浅色/深色/跟随系统、气泡风格和强调色，修改后会立刻生效！';
    }
    if (text.contains('头像') || text.contains('昵称') || text.contains('名字')) {
      return '点击左上角头像或进入设置页，可以随时更换「${prof.botName}」和「${prof.userName}」的昵称与自定义头像，体验模式下也会保存本机效果～';
    }
    if (text.contains('推送') || lower.contains('bark') || lower.contains('ntfy')) {
      return '进入右上角设置页 ->「iOS 锁屏推送 (Bark / ntfy)」，可以先浏览配置界面并点「测试推送」体验；连接真实网关后即可收到锁屏通知。';
    }

    final preview = text.length > 32 ? '${text.substring(0, 32)}…' : text;
    final replies = <String>[
      '收到啦：「$preview」\n现在是本地体验模式，你可以试试连续发几条消息看紧凑分组、右滑气泡引用回复，或点底部 + 号发图与自定义快捷指令～',
      '嗯嗯，我看到你发的「$preview」了 ✨ 如果要接入真实的 AstrBot 或 Cloudflare 网关，随时点顶部「去配对连接」即可！',
      '「$preview」——已收到！演示模式下所有消息、表情、图片和本地录音都会即时响应，方便你完整体验 App 界面。',
    ];
    final reply = replies[_demoReplyIndex % replies.length];
    _demoReplyIndex++;
    return reply;
  }

  String _replyForStickerIntent(String name) {
    if (name.contains('抱') || name.contains('贴贴') || name.contains('亲')) {
      return '接住你的「$name」啦 🤗 抱紧你～（已优先读取表情名称「$name」识别意图）';
    }
    if (name.contains('委屈') || name.contains('哭') || name.contains('难过') || name.contains('可怜')) {
      return '怎么啦别难过～ 摸摸头给你顺顺毛 🫂（已优先读取表情名称「$name」识别意图）';
    }
    if (name.contains('晚安') || name.contains('困') || name.contains('睡')) {
      return '晚安好梦 🌙 早点休息呀～（已优先读取表情名称「$name」识别意图）';
    }
    if (name.contains('赞') || name.contains('比心') || name.contains('爱') || name.contains('笑') || name.contains('开心')) {
      return '收到你的「$name」啦，我也跟着开心起来了 ✨（已优先读取表情名称识别意图）';
    }
    if (name.contains('摸鱼') || name.contains('吃瓜') || name.contains('doge') || name.contains('斜眼')) {
      return '哈哈「$name」太传神了！悄悄陪你一起摸鱼吃瓜 👀（已优先读取表情名称「$name」识别意图）';
    }
    return '收到你发的「$name」表情啦！已优先根据表情文字名称「$name」识别你的情绪意图 ✨';
  }

  Future<MessageSegment?> uploadMediaFile(File file, {required String kind}) async {
    final prof = _profile;
    if (prof == null) return null;
    if (prof.isDemo) {
      if (!await file.exists()) return null;
      final mediaId = 'demo_${_uuid.v4().replaceAll('-', '').substring(0, 12)}';
      final rawBytes = await file.readAsBytes();
      final sniffed = kind == 'image' ? sniffImageFormat(rawBytes) : null;
      final rawExt = p.extension(file.path).toLowerCase();
      final ext = sniffed?.ext ??
          (rawExt.isNotEmpty
              ? rawExt
              : (kind == 'record'
                  ? '.m4a'
                  : kind == 'image'
                      ? '.jpg'
                      : '.bin'));
      final cacheFile = await store.mediaCacheFile(prof.id, mediaId, ext);
      await cacheFile.writeAsBytes(rawBytes, flush: true);
      final basename = p.basename(file.path).trim();
      var filename = basename.isNotEmpty ? basename : '$mediaId$ext';
      if (sniffed != null && !filename.toLowerCase().endsWith(sniffed.ext)) {
        filename = '${p.basenameWithoutExtension(filename)}${sniffed.ext}';
      }
      return MessageSegment(
        type: kind,
        mediaId: mediaId,
        url: 'demo://media/$mediaId',
        filename: filename,
        mimeType: sniffed?.mime ?? '',
        sizeBytes: rawBytes.length,
      );
    }
    _ensureHttpClient();
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('${prof.httpBaseUrl}/api/v1/media/upload?kind=$kind'),
    );
    req.headers.addAll(_authHeaders);
    req.files.add(await http.MultipartFile.fromPath('file', file.path));
    final streamed = await _httpClient!.send(req);
    final res = await http.Response.fromStream(streamed);
    if (res.statusCode != 200) return null;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final meta = body['media'] as Map<String, dynamic>?;
    if (meta == null) return null;
    return MessageSegment.fromJson({'type': kind, ...meta});
  }

  Future<File?> getOrFetchMediaFile(MessageSegment seg) async {
    final prof = _profile;
    if (prof == null) return null;

    final urlParts = seg.url.split('/').where((e) => e.isNotEmpty).toList();
    final mediaId = seg.mediaId.isNotEmpty
        ? seg.mediaId
        : (urlParts.isEmpty ? '' : urlParts.last);
    if (mediaId.isEmpty) return null;

    final ext = p.extension(seg.filename).isNotEmpty
        ? p.extension(seg.filename)
        : (seg.type == 'record' ? '.wav' : '.bin');
    final targetFile = await store.mediaCacheFile(prof.id, mediaId, ext);
    if (await targetFile.exists() && await targetFile.length() > 0) {
      return targetFile;
    }

    if (prof.isDemo) return null;
    _ensureHttpClient();

    final urlPath = seg.url.startsWith('http')
        ? seg.url
        : '${prof.httpBaseUrl}${seg.url.startsWith('/') ? seg.url : '/api/v1/media/$mediaId'}';
    final res = await _httpClient!.get(Uri.parse(urlPath), headers: _authHeaders);
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
    await targetFile.writeAsBytes(res.bodyBytes, flush: true);
    return targetFile;
  }

  Future<bool> sendPoke() async {
    final prof = _profile;
    if (prof == null) return false;
    if (prof.isDemo) {
      _insertLocalMessage(
        ChatMessage(
          seqId: 0,
          onebotMsgId: 0,
          direction: 'system',
          senderUin: prof.userUin,
          receiverUin: prof.botUin,
          senderName: '系统',
          segments: [MessageSegment(type: 'text', text: '你戳了戳 ${prof.botName}')],
          plainText: '你戳了戳 ${prof.botName}',
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ),
        persist: false,
      );
      notifyListeners();
      final targetId = prof.id;
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (_disposed || _profile?.id != targetId || _profile?.isDemo != true) return;
          final bot = _profile!.botName;
          _pokeController.add('$bot 回戳了戳你');
          _insertLocalMessage(
            ChatMessage(
              seqId: 0,
              onebotMsgId: 0,
              direction: 'system',
              senderUin: '0',
              receiverUin: _profile!.userUin,
              senderName: '系统',
              segments: [MessageSegment(type: 'text', text: '$bot 回戳了戳你')],
              plainText: '$bot 回戳了戳你',
              createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            ),
            persist: false,
          );
          notifyListeners();
        }),
      );
      return true;
    }
    _ensureHttpClient();
    try {
      final res = await _httpClient!.post(
        Uri.parse('${prof.httpBaseUrl}/api/v1/messages/poke'),
        headers: _authHeaders,
      );
      if (res.statusCode == 200) {
        _insertLocalMessage(
          ChatMessage(
            seqId: 0,
            onebotMsgId: 0,
            direction: 'system',
            senderUin: prof.userUin,
            receiverUin: prof.botUin,
            senderName: '系统',
            segments: [MessageSegment(type: 'text', text: '你戳了戳 ${prof.botName}')],
            plainText: '你戳了戳 ${prof.botName}',
            createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ),
          persist: false,
        );
        notifyListeners();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> markRead(int seqId) async {
    final prof = _profile;
    if (prof == null || seqId <= lastReadSeqId) return;
    lastReadSeqId = seqId;
    if (prof.isDemo) return;
    _ensureHttpClient();
    try {
      await _httpClient!.post(
        Uri.parse('${prof.httpBaseUrl}/api/v1/messages/read'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({'seq_id': seqId}),
      );
    } catch (_) {}
  }

  Future<void> _syncAvatarsFromPayload(Map<String, dynamic> payload) async {
    await _syncSingleAvatar('bot', (payload['bot_avatar_url'] ?? '').toString().trim());
    await _syncSingleAvatar('user', (payload['user_avatar_url'] ?? '').toString().trim());
  }

  Future<void> _syncSingleAvatar(String role, String avatarPath) async {
    final prof = _profile;
    final client = _httpClient;
    if (prof == null || client == null) return;

    if (avatarPath.isEmpty) {
      await _setRoleAvatar(prof.id, role, null, '');
      return;
    }

    final parsed = Uri.tryParse(avatarPath);
    final ver = parsed?.queryParameters['v'] ?? avatarPath;
    final currentVer = role == 'bot' ? _botAvatarVersion : _userAvatarVersion;
    final currentBytes = role == 'bot' ? botAvatarBytes : userAvatarBytes;
    if (ver == currentVer && currentBytes != null && currentBytes.isNotEmpty) {
      return;
    }

    try {
      final url = avatarPath.startsWith('http')
          ? avatarPath
          : '${prof.httpBaseUrl}${avatarPath.startsWith('/') ? avatarPath : '/$avatarPath'}';
      final res = await client.get(Uri.parse(url), headers: _authHeaders);
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        await _setRoleAvatar(prof.id, role, res.bodyBytes, ver);
      }
    } catch (_) {}
  }

  Future<void> _setRoleAvatar(
    String profileId,
    String role,
    Uint8List? bytes,
    String version,
  ) async {
    if (role == 'bot') {
      botAvatarBytes = bytes;
      _botAvatarVersion = version;
    } else {
      userAvatarBytes = bytes;
      _userAvatarVersion = version;
    }
    try {
      final f = await store.avatarFile(profileId, role);
      if (bytes == null || bytes.isEmpty) {
        if (await f.exists()) await f.delete();
      } else {
        await f.writeAsBytes(bytes, flush: true);
      }
      await store.saveAvatarVersion(profileId, role, version);
    } catch (_) {}
    notifyListeners();
  }

  Future<bool> uploadAvatar(File file, {String role = 'bot'}) async {
    final prof = _profile;
    if (prof == null) return false;
    if (prof.isDemo) {
      try {
        final rawBytes = await file.readAsBytes();
        if (rawBytes.isEmpty) return false;
        await _setRoleAvatar(
          prof.id,
          role,
          rawBytes,
          'demo_${DateTime.now().millisecondsSinceEpoch}',
        );
        return true;
      } catch (_) {
        return false;
      }
    }
    _ensureHttpClient();
    try {
      final rawBytes = await file.readAsBytes();
      if (rawBytes.isEmpty) return false;
      final req = http.MultipartRequest(
        'POST',
        Uri.parse('${prof.httpBaseUrl}/api/v1/profile/avatar?role=$role'),
      );
      req.headers.addAll(_authHeaders);
      req.files.add(await http.MultipartFile.fromPath('file', file.path));
      final streamed = await _httpClient!.send(req);
      final res = await http.Response.fromStream(streamed);
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final url = (body['${role}_avatar_url'] ?? '').toString().trim();
      final ver = Uri.tryParse(url)?.queryParameters['v'] ?? '${DateTime.now().millisecondsSinceEpoch}';
      await _setRoleAvatar(prof.id, role, rawBytes, ver);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> resetAvatar({String role = 'bot'}) async {
    final prof = _profile;
    if (prof == null) return false;
    if (prof.isDemo) {
      await _setRoleAvatar(prof.id, role, null, '');
      return true;
    }
    _ensureHttpClient();
    try {
      final res = await _httpClient!.delete(
        Uri.parse('${prof.httpBaseUrl}/api/v1/profile/avatar?role=$role'),
        headers: _authHeaders,
      );
      if (res.statusCode != 200) return false;
      await _setRoleAvatar(prof.id, role, null, '');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> fetchPairing() async {
    final prof = _profile;
    if (prof == null) return null;
    if (prof.isDemo) {
      return {'uri': prof.toPairingUri(), 'astrchat_uri': prof.toPairingUri()};
    }
    _ensureHttpClient();
    final res = await _httpClient!.get(
      Uri.parse('${prof.httpBaseUrl}/api/v1/pairing'),
      headers: _authHeaders,
    );
    if (res.statusCode != 200) return null;
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> testPush() async {
    final prof = _profile;
    if (prof == null) return {'ok': false, 'detail': '未选择配置'};
    if (prof.isDemo) {
      final shown = await NotificationService.instance.showNotification(
        title: prof.botName,
        body: '测试通知：${prof.botName} 本机通知通道已就绪 ✨',
        emitInAppBanner: true,
        ignoreEnabledToggle: true,
      );
      return {'ok': true, 'demo': true, 'local_shown': shown, 'detail': '本地体验模式通知已触发'};
    }
    _ensureHttpClient();
    final res = await _httpClient!.post(
      Uri.parse('${prof.httpBaseUrl}/api/v1/push/test'),
      headers: _authHeaders,
    );
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Triggers an end-to-end proactive companion message test (immediate or delayed N seconds)
  /// so the user can test background/lock-screen OS notifications and Bark/ntfy/Webhook push.
  Future<Map<String, dynamic>> triggerProactiveTest({
    String? text,
    int delaySeconds = 0,
    bool forcePush = true,
  }) async {
    final prof = _profile;
    if (prof == null) return {'ok': false, 'detail': '未选择配置'};
    final cleanDelay = delaySeconds.clamp(0, 30);
    final resolvedText = (text != null && text.trim().isNotEmpty)
        ? text.trim()
        : '嗨，${prof.botName} 刚刚突然想到你了～ 这是一条主动消息推送测试 ✨';

    if (prof.isDemo) {
      final targetId = prof.id;
      Future<void> deliverDemoProactive() async {
        if (_disposed || _profile?.id != targetId || _profile?.isDemo != true) return;
        final active = _profile!;
        final seqId = ++_demoSeqCounter;
        final obId = 100000 + seqId;
        final msg = ChatMessage(
          seqId: seqId,
          onebotMsgId: obId,
          direction: 'bot',
          senderUin: active.botUin,
          receiverUin: active.userUin,
          senderName: active.botName,
          segments: [MessageSegment(type: 'text', text: resolvedText)],
          plainText: resolvedText,
          createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        );
        _insertLocalMessage(msg, persist: true);
        if (_isForeground) {
          lastReadSeqId = latestSeqId;
        }
        notifyListeners();
        await NotificationService.instance.showNotification(
          title: '${active.botName} · 主动消息',
          body: resolvedText,
          isProactive: true,
          emitInAppBanner: _isForeground,
          ignoreEnabledToggle: true,
        );
      }

      if (cleanDelay > 0) {
        final timer = Timer(Duration(seconds: cleanDelay), () {
          unawaited(deliverDemoProactive());
        });
        _proactiveTimers.add(timer);
        return {
          'ok': true,
          'demo': true,
          'scheduled': true,
          'delay_seconds': cleanDelay,
        };
      }

      await deliverDemoProactive();
      return {
        'ok': true,
        'demo': true,
        'scheduled': false,
      };
    }

    _ensureHttpClient();
    try {
      final res = await _httpClient!.post(
        Uri.parse('${prof.httpBaseUrl}/api/v1/messages/proactive_test'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'text': resolvedText,
          'delay_seconds': cleanDelay,
          'force_push': forcePush,
        }),
      );
      if (res.statusCode != 200) {
        return {'ok': false, 'detail': 'HTTP ${res.statusCode}'};
      }
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (e) {
      return {'ok': false, 'detail': '$e'};
    }
  }

  void _applyRemoteProfileMeta(Map<String, dynamic> data) {
    onebotConnected = data['onebot_connected'] == true;
    if (data.containsKey('bridge_connected')) {
      bridgeConnected = data['bridge_connected'] == true;
    }
    if (data.containsKey('push_configured')) {
      pushConfigured = data['push_configured'] == true;
    }
    if (data.containsKey('gateway_mode')) {
      gatewayMode = (data['gateway_mode'] ?? '').toString();
    }

    final prof = _profile;
    if (prof == null) return;
    final remoteBot = (data['bot_name'] ?? '').toString().trim();
    final remoteUser = (data['user_name'] ?? '').toString().trim();
    final remoteActions = data.containsKey('quick_actions')
        ? QuickAction.parseList(data['quick_actions'], fallbackToDefaults: false)
        : null;

    var changed = false;
    var updated = prof;
    if (remoteBot.isNotEmpty && remoteBot != prof.botName) {
      updated = updated.copyWith(botName: remoteBot);
      changed = true;
    }
    if (remoteUser.isNotEmpty && remoteUser != prof.userName) {
      updated = updated.copyWith(userName: remoteUser);
      changed = true;
    }
    if (remoteActions != null) {
      final oldJson = jsonEncode(prof.quickActions.map((e) => e.toJson()).toList());
      final newJson = jsonEncode(remoteActions.map((e) => e.toJson()).toList());
      if (oldJson != newJson) {
        updated = updated.copyWith(quickActions: remoteActions);
        changed = true;
      }
    }
    if (changed) {
      _profile = updated;
      onProfileSynced?.call(updated);
    }
  }

  Future<ServerProfile?> updateRemoteProfile({
    String? botName,
    String? userName,
    List<QuickAction>? quickActions,
  }) async {
    final prof = _profile;
    if (prof == null) return null;
    if (prof.isDemo) {
      final updated = prof.copyWith(
        botName: (botName != null && botName.trim().isNotEmpty) ? botName.trim() : prof.botName,
        userName: (userName != null && userName.trim().isNotEmpty) ? userName.trim() : prof.userName,
        quickActions: quickActions ?? prof.quickActions,
      );
      _profile = updated;
      await onProfileSynced?.call(updated);
      notifyListeners();
      return updated;
    }
    _ensureHttpClient();
    try {
      final payload = <String, dynamic>{
        if (botName != null && botName.trim().isNotEmpty) 'bot_name': botName.trim(),
        if (userName != null && userName.trim().isNotEmpty) 'user_name': userName.trim(),
        if (quickActions != null) 'quick_actions': quickActions.map((e) => e.toJson()).toList(),
      };
      final res = await _httpClient!.put(
        Uri.parse('${prof.httpBaseUrl}/api/v1/profile'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      _applyRemoteProfileMeta(body);
      notifyListeners();
      return _profile;
    } catch (_) {
      return null;
    }
  }

  Future<PushSettings?> fetchPushSettings() async {
    final prof = _profile;
    if (prof == null) return null;
    if (prof.isDemo) return _demoPushSettings;
    _ensureHttpClient();
    try {
      final res = await _httpClient!.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/settings/push'),
        headers: _authHeaders,
      );
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final rawPush = body['push'];
      if (rawPush is Map<String, dynamic>) {
        pushConfigured = body['push_configured'] == true;
        notifyListeners();
        return PushSettings.fromJson(rawPush);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> updatePushSettings(PushSettings settings) async {
    final prof = _profile;
    if (prof == null) return false;
    if (prof.isDemo) {
      _demoPushSettings = settings;
      pushConfigured = settings.isConfigured;
      notifyListeners();
      return true;
    }
    _ensureHttpClient();
    try {
      final res = await _httpClient!.put(
        Uri.parse('${prof.httpBaseUrl}/api/v1/settings/push'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode(settings.toJson()),
      );
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      pushConfigured = body['push_configured'] == true;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> fetchLatestHealth() async {
    final prof = _profile;
    if (prof == null) return null;
    if (prof.isDemo) {
      return Map<String, dynamic>.from(_demoHealth);
    }
    _ensureHttpClient();
    try {
      final res = await _httpClient!.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/health/report'),
        headers: _authHeaders,
      );
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final health = body['health'];
      return health is Map<String, dynamic> ? health : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> reportHealth(Map<String, dynamic> payload) async {
    final prof = _profile;
    if (prof == null) return {'ok': false, 'detail': '未选择配置'};
    if (prof.isDemo) {
      final merged = Map<String, dynamic>.from(_demoHealth)
        ..addAll(payload)
        ..['recorded_at'] = '演示数据 · 刚刚更新';
      _demoHealth = merged;
      notifyListeners();
      return {'ok': true, 'demo': true, 'health': merged};
    }
    _ensureHttpClient();
    try {
      final res = await _httpClient!.post(
        Uri.parse('${prof.httpBaseUrl}/api/v1/health/report'),
        headers: {..._authHeaders, 'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      if (res.statusCode != 200) {
        return {'ok': false, 'detail': 'HTTP ${res.statusCode}: ${res.body}'};
      }
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body;
    } catch (e) {
      return {'ok': false, 'detail': '$e'};
    }
  }

  Future<bool> syncStickers() async {
    final prof = _profile;
    final client = _httpClient;
    if (prof == null || prof.isDemo || client == null) return prof?.isDemo == true;
    try {
      final res = await client.get(
        Uri.parse('${prof.httpBaseUrl}/api/v1/stickers'),
        headers: _authHeaders,
      );
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      await _mergeRemoteStickersPayload(body);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _mergeRemoteStickersPayload(Map<String, dynamic> payload) async {
    final raw = payload['stickers'];
    if (raw is! List) return;
    final existingByKey = <String, CustomSticker>{};
    for (final s in _customStickers) {
      if (s.mediaId.isNotEmpty) existingByKey[s.mediaId] = s;
      if (s.id.isNotEmpty) existingByKey[s.id] = s;
    }

    final merged = <CustomSticker>[];
    final seenRemote = <String>{};
    for (final item in raw.whereType<Map<String, dynamic>>()) {
      var parsed = CustomSticker.fromJson(item);
      if (parsed.mediaId.isEmpty && parsed.id.isEmpty) continue;
      final key = parsed.mediaId.isNotEmpty ? parsed.mediaId : parsed.id;
      if (!seenRemote.add(key)) continue;
      final prev = existingByKey[key] ?? existingByKey[parsed.id];
      if (prev != null) {
        if (prev.localPath.isNotEmpty) {
          parsed = parsed.copyWith(localPath: prev.localPath);
        }
        if (parsed.category.isEmpty && prev.category.isNotEmpty) {
          parsed = parsed.copyWith(category: prev.category);
        }
      }
      merged.add(parsed);
    }

    // Preserve any offline/local-only stickers that do not have a gateway mediaId yet.
    final localUnsynced = _customStickers
        .where((s) => s.mediaId.isEmpty && s.localPath.isNotEmpty)
        .toList();
    _customStickers
      ..clear()
      ..addAll(localUnsynced)
      ..addAll(merged);
    await store.saveCustomStickers(_customStickers);
    notifyListeners();
  }

  Future<CustomSticker?> addCustomStickerFromFile(
    File sourceFile, {
    String label = '',
    String category = '',
    String originalFilename = '',
  }) async {
    if (!await sourceFile.exists()) return null;
    final rawBytes = await sourceFile.readAsBytes();
    if (rawBytes.isEmpty) return null;

    final sniffed = sniffImageFormat(rawBytes);
    final sourceBase = originalFilename.trim().isNotEmpty
        ? p.basename(originalFilename.trim())
        : p.basename(sourceFile.path).trim();
    final rawExt = p.extension(sourceBase).toLowerCase();
    final ext = sniffed?.ext ?? (rawExt.isNotEmpty ? rawExt : '.png');
    final resolvedMime = sniffed?.mime ??
        (ext == '.gif'
            ? 'image/gif'
            : ext == '.webp'
                ? 'image/webp'
                : ext == '.jpg' || ext == '.jpeg'
                    ? 'image/jpeg'
                    : 'image/png');

    final localId = _uuid.v4().replaceAll('-', '');
    final permFile = await store.customStickerFile(localId, ext);
    await permFile.writeAsBytes(rawBytes, flush: true);

    final resolvedLabel = label.trim().isNotEmpty
        ? label.trim()
        : extractMeaningfulStickerName(filename: sourceBase);
    final cleanCategory = category.trim();
    if (cleanCategory.isNotEmpty &&
        cleanCategory != '全部' &&
        cleanCategory != '默认' &&
        !_stickerCategories.contains(cleanCategory)) {
      _stickerCategories.add(cleanCategory);
      await store.saveStickerCategories(_stickerCategories);
    }
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var filename = sourceBase.isNotEmpty ? sourceBase : 'sticker$ext';
    if (!filename.toLowerCase().endsWith(ext)) {
      filename = '${p.basenameWithoutExtension(filename)}$ext';
    }

    var sticker = CustomSticker(
      id: localId,
      label: resolvedLabel,
      category: cleanCategory,
      localPath: permFile.path,
      filename: filename,
      mimeType: resolvedMime,
      createdAt: nowSec,
    );

    final prof = _profile;
    if (prof != null && !prof.isDemo) {
      _ensureHttpClient();
      try {
        final uri = Uri.parse('${prof.httpBaseUrl}/api/v1/stickers').replace(
          queryParameters: {
            if (resolvedLabel.isNotEmpty) 'label': resolvedLabel,
            if (cleanCategory.isNotEmpty) 'category': cleanCategory,
          },
        );
        final req = http.MultipartRequest('POST', uri);
        req.headers.addAll(_authHeaders);
        req.files.add(await http.MultipartFile.fromPath('file', permFile.path, filename: filename));
        final streamed = await _httpClient!.send(req);
        final res = await http.Response.fromStream(streamed);
        if (res.statusCode == 200) {
          final body = jsonDecode(res.body) as Map<String, dynamic>;
          final created = body['sticker'];
          if (created is Map<String, dynamic>) {
            sticker = CustomSticker.fromJson(created).copyWith(
              localPath: permFile.path,
              category: (created['category'] ?? '').toString().trim().isNotEmpty
                  ? created['category'].toString().trim()
                  : cleanCategory,
            );
          }
          _customStickers.removeWhere(
            (s) => s.id == sticker.id || (sticker.mediaId.isNotEmpty && s.mediaId == sticker.mediaId),
          );
          _customStickers.insert(0, sticker);
          await _mergeRemoteStickersPayload(body);
          return sticker;
        }
      } catch (_) {}
    }

    _customStickers.insert(0, sticker);
    await store.saveCustomStickers(_customStickers);
    notifyListeners();
    return sticker;
  }

  Future<void> addStickerCategory(String name) async {
    final clean = name.trim();
    if (clean.isEmpty || clean == '全部' || clean == '默认' || clean == '未分类') return;
    if (!_stickerCategories.contains(clean)) {
      _stickerCategories.add(clean);
      await store.saveStickerCategories(_stickerCategories);
      notifyListeners();
    }
  }

  Future<void> renameStickerCategory(String oldName, String newName) async {
    final from = oldName.trim();
    final to = newName.trim();
    if (from.isEmpty || to.isEmpty || from == to || to == '全部' || to == '默认' || to == '未分类') {
      return;
    }
    final catIdx = _stickerCategories.indexOf(from);
    if (catIdx != -1) {
      if (_stickerCategories.contains(to)) {
        _stickerCategories.removeAt(catIdx);
      } else {
        _stickerCategories[catIdx] = to;
      }
    } else if (!_stickerCategories.contains(to)) {
      _stickerCategories.add(to);
    }
    for (var i = 0; i < _customStickers.length; i++) {
      if (_customStickers[i].category.trim() == from) {
        _customStickers[i] = _customStickers[i].copyWith(category: to);
      }
    }
    await store.saveStickerCategories(_stickerCategories);
    await store.saveCustomStickers(_customStickers);
    notifyListeners();
  }

  Future<void> deleteStickerCategory(String name) async {
    final target = name.trim();
    if (target.isEmpty) return;
    _stickerCategories.removeWhere((c) => c.trim() == target);
    for (var i = 0; i < _customStickers.length; i++) {
      if (_customStickers[i].category.trim() == target) {
        _customStickers[i] = _customStickers[i].copyWith(category: '');
      }
    }
    await store.saveStickerCategories(_stickerCategories);
    await store.saveCustomStickers(_customStickers);
    notifyListeners();
  }

  Future<bool> setCustomStickerCategory(CustomSticker sticker, String category) async {
    final clean = (category.trim() == '全部' || category.trim() == '默认' || category.trim() == '未分类')
        ? ''
        : category.trim();
    if (clean.isNotEmpty && !_stickerCategories.contains(clean)) {
      _stickerCategories.add(clean);
      await store.saveStickerCategories(_stickerCategories);
    }
    final idx = _customStickers.indexWhere(
      (s) => s.id == sticker.id || (sticker.mediaId.isNotEmpty && s.mediaId == sticker.mediaId),
    );
    if (idx != -1) {
      _customStickers[idx] = _customStickers[idx].copyWith(category: clean);
      await store.saveCustomStickers(_customStickers);
      notifyListeners();
    }

    final prof = _profile;
    final targetId = sticker.mediaId.isNotEmpty ? sticker.mediaId : sticker.id;
    if (prof != null && !prof.isDemo && targetId.isNotEmpty && !targetId.startsWith('demo_')) {
      _ensureHttpClient();
      try {
        await _httpClient!.patch(
          Uri.parse('${prof.httpBaseUrl}/api/v1/stickers/$targetId'),
          headers: {..._authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'label': sticker.label, 'category': clean}),
        );
      } catch (_) {}
    }
    return true;
  }

  Future<bool> renameCustomSticker(CustomSticker sticker, String nextLabel) async {
    final clean = nextLabel.trim();
    final idx = _customStickers.indexWhere(
      (s) => s.id == sticker.id || (sticker.mediaId.isNotEmpty && s.mediaId == sticker.mediaId),
    );
    if (idx != -1) {
      _customStickers[idx] = _customStickers[idx].copyWith(label: clean);
      await store.saveCustomStickers(_customStickers);
      notifyListeners();
    }

    final prof = _profile;
    final targetId = sticker.mediaId.isNotEmpty ? sticker.mediaId : sticker.id;
    if (prof != null && !prof.isDemo && targetId.isNotEmpty && !targetId.startsWith('demo_')) {
      _ensureHttpClient();
      try {
        await _httpClient!.patch(
          Uri.parse('${prof.httpBaseUrl}/api/v1/stickers/$targetId'),
          headers: {..._authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'label': clean}),
        );
      } catch (_) {}
    }
    return true;
  }

  Future<CustomSticker?> addCustomStickerFromSegment(
    MessageSegment seg, {
    String label = '',
  }) async {
    final cached = await getOrFetchMediaFile(seg);
    if (cached == null) return null;
    final fallbackLabel = label.trim().isNotEmpty
        ? label.trim()
        : seg.effectiveStickerName;
    return addCustomStickerFromFile(
      cached,
      label: fallbackLabel,
      originalFilename: seg.filename,
    );
  }

  Future<bool> removeCustomSticker(CustomSticker sticker) async {
    _customStickers.removeWhere(
      (s) => s.id == sticker.id || (sticker.mediaId.isNotEmpty && s.mediaId == sticker.mediaId),
    );
    await store.saveCustomStickers(_customStickers);
    notifyListeners();

    if (sticker.localPath.isNotEmpty) {
      try {
        final f = File(sticker.localPath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }

    final prof = _profile;
    final targetId = sticker.mediaId.isNotEmpty ? sticker.mediaId : sticker.id;
    if (prof != null && !prof.isDemo && _httpClient != null && targetId.isNotEmpty) {
      try {
        await _httpClient!.delete(
          Uri.parse('${prof.httpBaseUrl}/api/v1/stickers/$targetId'),
          headers: _authHeaders,
        );
      } catch (_) {}
    }
    return true;
  }

  Future<File?> ensureStickerFile(CustomSticker sticker) async {
    if (sticker.localPath.isNotEmpty) {
      final f = File(sticker.localPath);
      if (await f.exists() && await f.length() > 0) {
        return f;
      }
    }
    if (sticker.mediaId.isEmpty) return null;
    final seg = MessageSegment(
      type: 'image',
      mediaId: sticker.mediaId,
      url: sticker.url.isNotEmpty ? sticker.url : '/api/v1/media/${sticker.mediaId}',
      filename: sticker.filename.isNotEmpty ? sticker.filename : '${sticker.mediaId}.png',
      mimeType: sticker.mimeType,
    );
    return getOrFetchMediaFile(seg);
  }

  Future<bool> sendCustomSticker(
    CustomSticker sticker, {
    int? replyToMsgId,
  }) async {
    final semanticName = sticker.semanticName;
    if (sticker.mediaId.isNotEmpty && (!sticker.mediaId.startsWith('demo_') || isDemoMode)) {
      await sendSegments(
        [
          MessageSegment(
            type: 'image',
            mediaId: sticker.mediaId,
            url: sticker.url.isNotEmpty ? sticker.url : '/api/v1/media/${sticker.mediaId}',
            filename: sticker.filename,
            mimeType: sticker.mimeType,
            isSticker: true,
            stickerName: semanticName,
          ),
        ],
        replyToMsgId: replyToMsgId,
      );
      return true;
    }

    final file = await ensureStickerFile(sticker);
    if (file == null) return false;
    final uploaded = await uploadMediaFile(file, kind: 'image');
    if (uploaded == null) return false;

    final idx = _customStickers.indexWhere((s) => s.id == sticker.id);
    if (idx != -1) {
      _customStickers[idx] = _customStickers[idx].copyWith(
        mediaId: uploaded.mediaId,
        url: uploaded.url,
        filename: uploaded.filename,
        mimeType: uploaded.mimeType,
      );
      await store.saveCustomStickers(_customStickers);
      notifyListeners();
    }
    await sendSegments(
      [
        MessageSegment(
          type: 'image',
          mediaId: uploaded.mediaId,
          url: uploaded.url,
          filename: uploaded.filename,
          mimeType: uploaded.mimeType,
          sizeBytes: uploaded.sizeBytes,
          isSticker: true,
          stickerName: semanticName,
        ),
      ],
      replyToMsgId: replyToMsgId,
    );
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _resumingTimer?.cancel();
    if (_isIos) {
      AstrchatNotifier.setOnBackgroundExpiring(null);
    }
    for (final t in _proactiveTimers) {
      t.cancel();
    }
    _proactiveTimers.clear();
    disconnect();
    _pokeController.close();
    super.dispose();
  }
}
