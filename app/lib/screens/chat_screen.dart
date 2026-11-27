import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../models/chat_message.dart';
import '../models/custom_sticker.dart';
import '../models/server_profile.dart';
import '../services/face_catalog.dart';
import '../services/gateway_client.dart';
import '../services/notification_service.dart';
import '../services/sticker_intent.dart';
import '../theme/yeling_theme.dart';
import '../widgets/custom_sticker_sheet.dart';
import '../widgets/message_bubble.dart';
import '../widgets/proactive_test_sheet.dart';
import '../widgets/quick_actions_sheet.dart';
import '../widgets/yeling_avatar.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';

/// Returns true when the app lifecycle transition puts the client out of active
/// view and should allow offline push delivery (Bark/ntfy).
bool shouldReportBackgroundLifecycle(
  AppLifecycleState state, {
  required bool isDesktop,
}) {
  if (state == AppLifecycleState.resumed) {
    return false;
  }
  if (state == AppLifecycleState.inactive) {
    return !isDesktop;
  }
  return true;
}

/// Returns true when a desktop key event should submit a chat message
/// rather than inserting a newline or confirming an IME composition.
bool shouldSubmitDesktopEnter(
  KeyEvent event,
  TextEditingValue value, {
  required bool isShiftPressed,
}) {
  if (event is! KeyDownEvent) return false;
  if (event.logicalKey != LogicalKeyboardKey.enter &&
      event.logicalKey != LogicalKeyboardKey.numpadEnter) {
    return false;
  }
  if (isShiftPressed) return false;
  if (value.isComposingRangeValid) return false;
  return true;
}

/// Returns true when two adjacent messages should be separated by a timestamp divider.
bool shouldShowTimeDivider(ChatMessage? prev, ChatMessage current) {
  if (current.createdAt <= 0) return false;
  if (prev == null || prev.createdAt <= 0) return true;
  return (current.createdAt - prev.createdAt).abs() >= 300;
}

/// Returns true when [current] belongs visually to the same sender burst as [prev].
bool isCompactBurstContinuation(ChatMessage? prev, ChatMessage current) {
  if (prev == null || prev.isSystem || current.isSystem) return false;
  if (prev.direction != current.direction) return false;
  if (prev.senderName != current.senderName) return false;
  if (shouldShowTimeDivider(prev, current)) return false;
  return (current.createdAt - prev.createdAt).abs() <= 180;
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.profiles,
    required this.activeProfile,
    required this.gateway,
    required this.onSelectProfile,
    required this.onUpsertProfile,
    required this.onDeleteProfile,
  });

  final List<ServerProfile> profiles;
  final ServerProfile activeProfile;
  final GatewayClient gateway;
  final Future<void> Function(ServerProfile profile) onSelectProfile;
  final Future<void> Function(ServerProfile profile) onUpsertProfile;
  final Future<void> Function(String profileId) onDeleteProfile;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocusNode = FocusNode(onKeyEvent: _handleComposerKeyEvent);
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  final AudioRecorder _recorder = AudioRecorder();

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  bool get _isMobile => !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  KeyEventResult _handleComposerKeyEvent(FocusNode node, KeyEvent event) {
    if (!_isDesktop) return KeyEventResult.ignored;
    if (shouldSubmitDesktopEnter(
      event,
      _inputCtrl.value,
      isShiftPressed: HardwareKeyboard.instance.isShiftPressed,
    )) {
      _sendText();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  StreamSubscription<String>? _pokeSub;
  StreamSubscription<InAppBannerNotice>? _bannerSub;
  Timer? _bannerTimer;
  InAppBannerNotice? _activeBanner;
  Timer? _recordTicker;
  final TextEditingController _searchCtrl = TextEditingController();
  bool _searchOpen = false;
  List<int> _searchMatchIndices = [];
  int _searchCursor = 0;
  int _lastMsgCount = 0;
  String _lastTailKey = '';
  double _lastKeyboardInset = 0;
  int _unreadWhileScrolledUp = 0;
  bool _showScrollToBottom = false;
  ChatMessage? _replyTarget;
  int? _highlightMsgId;
  String? _highlightStableKey;

  bool _showFaceDrawer = false;
  bool _showToolsDrawer = false;
  bool _hasDraftText = false;
  String _selectedFaceCategory = '全部';
  List<CustomSticker> _candidateStickers = const [];
  bool _voiceMode = false;
  bool _recording = false;
  bool _cancelRecordArmed = false;
  int _recordingSeconds = 0;
  bool _uploading = false;
  bool _loadingHistory = false;
  bool _hasMoreHistory = true;
  String? _recordingPath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.gateway.addListener(_onGatewayUpdate);
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_onInputChanged);
    _inputFocusNode.addListener(_onInputFocusChanged);
    _pokeSub = widget.gateway.onPoke.listen((text) {
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
    });
    _bannerSub = NotificationService.instance.onInAppBanner.listen((notice) {
      if (!mounted) return;
      HapticFeedback.lightImpact();
      _bannerTimer?.cancel();
      setState(() => _activeBanner = notice);
      _bannerTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _activeBanner = null);
      });
    });
    final initialMsgs = widget.gateway.messages;
    _lastMsgCount = initialMsgs.length;
    _lastTailKey = initialMsgs.isNotEmpty ? initialMsgs.last.stableKey : '';
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeProfile.id != widget.activeProfile.id) {
      final msgs = widget.gateway.messages;
      _lastMsgCount = msgs.length;
      _lastTailKey = msgs.isNotEmpty ? msgs.last.stableKey : '';
      _hasMoreHistory = true;
      _unreadWhileScrolledUp = 0;
      _showScrollToBottom = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.gateway.removeListener(_onGatewayUpdate);
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_onInputChanged);
    _inputFocusNode.removeListener(_onInputFocusChanged);
    _pokeSub?.cancel();
    _bannerSub?.cancel();
    _bannerTimer?.cancel();
    _recordTicker?.cancel();
    _searchCtrl.dispose();
    _inputCtrl.dispose();
    _inputFocusNode.dispose();
    _scrollCtrl.dispose();
    _recorder.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    final text = _inputCtrl.text;
    final hasText = text.trim().isNotEmpty;
    final candidates = matchCandidateStickers(widget.gateway.customStickers, text);
    final candidatesChanged = !_sameStickerList(candidates, _candidateStickers);
    if ((hasText != _hasDraftText || candidatesChanged) && mounted) {
      setState(() {
        _hasDraftText = hasText;
        _candidateStickers = candidates;
      });
    }
  }

  bool _sameStickerList(List<CustomSticker> a, List<CustomSticker> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].mediaId != b[i].mediaId) return false;
    }
    return true;
  }

  Future<void> _handleKeyboardInsertedContent(KeyboardInsertedContent content) async {
    final bytes = content.data;
    if (bytes == null || bytes.isEmpty || !mounted) return;
    final sniffed = sniffImageFormat(bytes);
    final mime = content.mimeType.toLowerCase();
    final ext = sniffed?.ext ??
        (mime.contains('gif')
            ? '.gif'
            : mime.contains('webp')
                ? '.webp'
                : (mime.contains('jpeg') || mime.contains('jpg'))
                    ? '.jpg'
                    : '.png');
    try {
      final tmpDir = await getTemporaryDirectory();
      final tmpFile = File(
        p.join(tmpDir.path, 'ime_sticker_${DateTime.now().millisecondsSinceEpoch}$ext'),
      );
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      await _uploadAndSend(tmpFile, kind: 'image');
    } catch (_) {}
  }

  Future<void> _sendCandidateSticker(CustomSticker sticker) async {
    final messenger = ScaffoldMessenger.of(context);
    final replyId = _replyTarget?.onebotMsgId;
    _inputCtrl.clear();
    setState(() {
      _hasDraftText = false;
      _candidateStickers = const [];
      _replyTarget = null;
    });
    final ok = await widget.gateway.sendCustomSticker(
      sticker,
      replyToMsgId: replyId != null && replyId > 0 ? replyId : null,
    );
    if (!mounted) return;
    if (ok) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } else {
      messenger.showSnackBar(
        const SnackBar(content: Text('表情包发送失败，请检查网络或文件')),
      );
    }
  }

  bool get _isActivelyTyping =>
      _inputFocusNode.hasFocus || _inputCtrl.text.isNotEmpty || _lastKeyboardInset > 0;

  void _onInputFocusChanged() {
    if (!mounted) return;
    if (_inputFocusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToBottom();
      });
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final view = views.first;
    final bottomInset = view.viewInsets.bottom / view.devicePixelRatio;
    final wasClosed = _lastKeyboardInset <= 20;
    final nowOpening = bottomInset > _lastKeyboardInset && bottomInset > 20;
    _lastKeyboardInset = bottomInset;
    if (nowOpening && (wasClosed || _inputFocusNode.hasFocus)) {
      if (_isNearBottom || _inputFocusNode.hasFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToBottom(jump: true);
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.gateway.setAppForeground(true);
      if (_isNearBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
      }
    } else if (shouldReportBackgroundLifecycle(state, isDesktop: _isDesktop)) {
      widget.gateway.setAppForeground(
        false,
        isInactiveOnly: state == AppLifecycleState.inactive,
      );
    }
  }

  /// With `ListView(reverse: true)`, offset `0.0` is always anchored at the newest message.
  bool get _isNearBottom {
    if (!_scrollCtrl.hasClients) return true;
    return _scrollCtrl.position.pixels <= 140;
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final nearBottom = pos.pixels <= 140;
    if (nearBottom && (_showScrollToBottom || _unreadWhileScrolledUp > 0)) {
      setState(() {
        _showScrollToBottom = false;
        _unreadWhileScrolledUp = 0;
      });
    } else if (!nearBottom && !_showScrollToBottom) {
      setState(() => _showScrollToBottom = true);
    }

    if (pos.maxScrollExtent > 0 &&
        (pos.maxScrollExtent - pos.pixels) <= 80 &&
        !_loadingHistory &&
        _hasMoreHistory &&
        widget.gateway.messages.isNotEmpty) {
      _loadOlderHistory();
    }
  }

  Future<void> _loadOlderHistory() async {
    if (_loadingHistory) return;
    setState(() => _loadingHistory = true);
    try {
      final loaded = await widget.gateway.loadOlderHistory();
      if (!mounted) return;
      if (!loaded) {
        _hasMoreHistory = false;
      }
    } finally {
      if (mounted) setState(() => _loadingHistory = false);
    }
  }

  void _onGatewayUpdate() {
    if (!mounted) return;
    final msgs = widget.gateway.messages;
    final count = msgs.length;
    final prevCount = _lastMsgCount;
    final delta = count - prevCount;
    final newTailKey = msgs.isNotEmpty ? msgs.last.stableKey : '';
    final tailChanged = newTailKey.isNotEmpty && newTailKey != _lastTailKey;
    final latestMsg = msgs.isNotEmpty ? msgs.last : null;
    _lastMsgCount = count;
    _lastTailKey = newTailKey;

    final isInitialLoad = prevCount == 0 && count > 0;
    final shouldFollowNewMsg = tailChanged &&
        (_isNearBottom || _isActivelyTyping || (latestMsg?.isUser == true));

    if (delta > 0 && tailChanged && !isInitialLoad && !shouldFollowNewMsg) {
      _unreadWhileScrolledUp += delta;
    }
    final refreshedCandidates = matchCandidateStickers(
      widget.gateway.customStickers,
      _inputCtrl.text,
    );
    if (!_sameStickerList(refreshedCandidates, _candidateStickers)) {
      _candidateStickers = refreshedCandidates;
    }
    setState(() {});

    if (isInitialLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
    } else if (shouldFollowNewMsg) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  void _scrollToBottom({bool jump = false}) {
    if (!_scrollCtrl.hasClients) return;
    if (jump || _scrollCtrl.position.pixels <= 1) {
      _scrollCtrl.jumpTo(0.0);
    } else {
      _scrollCtrl.animateTo(
        0.0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
    if (_showScrollToBottom || _unreadWhileScrolledUp > 0) {
      setState(() {
        _showScrollToBottom = false;
        _unreadWhileScrolledUp = 0;
      });
    }
  }

  void _scrollToMessageIndex(int idx, {String? stableKey, int? onebotMsgId}) {
    final msgs = widget.gateway.messages;
    if (idx < 0 || idx >= msgs.length || !_scrollCtrl.hasClients) return;
    // In a reversed ListView, index `msgs.length - 1` is at offset 0.0 and index 0 is at maxScrollExtent.
    final ratio = msgs.length <= 1 ? 0.0 : (msgs.length - 1 - idx) / (msgs.length - 1);
    final estOffset = ratio * _scrollCtrl.position.maxScrollExtent;
    _scrollCtrl.animateTo(
      estOffset.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOut,
    );
    setState(() {
      _highlightMsgId = onebotMsgId;
      _highlightStableKey = stableKey;
    });
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      if ((onebotMsgId != null && _highlightMsgId == onebotMsgId) ||
          (stableKey != null && _highlightStableKey == stableKey)) {
        setState(() {
          _highlightMsgId = null;
          _highlightStableKey = null;
        });
      }
    });
  }

  void _scrollToOnebotId(int onebotMsgId) {
    final idx = widget.gateway.messages.indexWhere((m) => m.onebotMsgId == onebotMsgId);
    if (idx == -1) return;
    _scrollToMessageIndex(idx, onebotMsgId: onebotMsgId);
  }

  void _runChatSearch(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      setState(() {
        _searchMatchIndices = [];
        _searchCursor = 0;
      });
      return;
    }
    final msgs = widget.gateway.messages;
    final matches = <int>[];
    for (var i = 0; i < msgs.length; i++) {
      final m = msgs[i];
      final hay = '${m.plainText} ${m.quotePreview}'.toLowerCase();
      if (hay.contains(q)) {
        matches.add(i);
      }
    }
    setState(() {
      _searchMatchIndices = matches;
      _searchCursor = matches.isNotEmpty ? matches.length - 1 : 0;
    });
    if (matches.isNotEmpty) {
      final targetIdx = matches[_searchCursor];
      final target = msgs[targetIdx];
      _scrollToMessageIndex(
        targetIdx,
        stableKey: target.stableKey,
        onebotMsgId: target.onebotMsgId > 0 ? target.onebotMsgId : null,
      );
    }
  }

  void _stepChatSearch(int delta) {
    if (_searchMatchIndices.isEmpty) return;
    final next = (_searchCursor + delta) % _searchMatchIndices.length;
    final resolved = next < 0 ? _searchMatchIndices.length - 1 : next;
    setState(() => _searchCursor = resolved);
    final idx = _searchMatchIndices[resolved];
    if (idx < widget.gateway.messages.length) {
      final target = widget.gateway.messages[idx];
      _scrollToMessageIndex(
        idx,
        stableKey: target.stableKey,
        onebotMsgId: target.onebotMsgId > 0 ? target.onebotMsgId : null,
      );
    }
  }

  Future<void> _sendText([String? overrideText]) async {
    final text = (overrideText ?? _inputCtrl.text).trim();
    if (text.isEmpty) return;
    if (overrideText == null) _inputCtrl.clear();
    final replyId = _replyTarget?.onebotMsgId;
    setState(() {
      _replyTarget = null;
      _showFaceDrawer = false;
      _showToolsDrawer = false;
    });
    await widget.gateway.sendSegments(
      [MessageSegment(type: 'text', text: text)],
      replyToMsgId: replyId != null && replyId > 0 ? replyId : null,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<void> _pickAndSendImage(ImageSource source) async {
    final picked = await _imagePicker.pickImage(source: source, imageQuality: 90);
    if (picked == null || !mounted) return;
    await _uploadAndSend(File(picked.path), kind: 'image');
  }

  Future<void> _pickAndSendFile() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = res?.files.single.path;
    if (path == null || !mounted) return;
    final ext = p.extension(path).toLowerCase();
    final kind = {'.png', '.jpg', '.jpeg', '.gif', '.webp'}.contains(ext)
        ? 'image'
        : {'.wav', '.mp3', '.ogg', '.m4a', '.aac'}.contains(ext)
            ? 'record'
            : {'.mp4', '.mov'}.contains(ext)
                ? 'video'
                : 'file';
    await _uploadAndSend(File(path), kind: kind);
  }

  Future<void> _uploadAndSend(File file, {required String kind}) async {
    setState(() => _uploading = true);
    try {
      final seg = await widget.gateway.uploadMediaFile(file, kind: kind);
      if (!mounted) return;
      if (seg == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('文件上传失败，请检查网络连接')),
        );
        return;
      }
      final replyId = _replyTarget?.onebotMsgId;
      setState(() {
        _replyTarget = null;
        _showToolsDrawer = false;
      });
      await widget.gateway.sendSegments(
        [seg],
        replyToMsgId: replyId != null && replyId > 0 ? replyId : null,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _startRecording() async {
    if (_recording) return;
    try {
      final ok = await _recorder.hasPermission();
      if (!ok) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请授予麦克风权限后再发送语音')),
        );
        return;
      }
      final tmpDir = await getTemporaryDirectory();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final useAac = !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS);
      var outPath = p.join(tmpDir.path, 'voice_$ts.${useAac ? 'm4a' : 'wav'}');
      try {
        await _recorder.start(
          useAac
              ? const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 24000)
              : const RecordConfig(encoder: AudioEncoder.wav),
          path: outPath,
        );
      } catch (_) {
        outPath = p.join(tmpDir.path, 'voice_$ts.wav');
        await _recorder.start(const RecordConfig(encoder: AudioEncoder.wav), path: outPath);
      }

      HapticFeedback.mediumImpact();
      _recordTicker?.cancel();
      _recordTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_recording) return;
        setState(() => _recordingSeconds++);
      });
      if (!mounted) return;
      setState(() {
        _recording = true;
        _cancelRecordArmed = false;
        _recordingSeconds = 0;
        _recordingPath = outPath;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _recording = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('录音不可用或未检测到麦克风：$e')),
      );
    }
  }

  Future<void> _finishRecording({bool cancel = false}) async {
    if (!_recording) return;
    _recordTicker?.cancel();
    final path = await _recorder.stop();
    final target = path ?? _recordingPath;
    if (mounted) {
      setState(() {
        _recording = false;
        _cancelRecordArmed = false;
        _recordingSeconds = 0;
      });
    }
    if (target == null) return;
    final file = File(target);
    if (cancel) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已取消发送语音'), duration: Duration(seconds: 1)),
        );
      }
      return;
    }
    if (await file.exists() && await file.length() > 0) {
      await _uploadAndSend(file, kind: 'record');
    }
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      await _finishRecording(cancel: false);
    } else {
      await _startRecording();
    }
  }

  Future<void> _triggerPoke() async {
    HapticFeedback.lightImpact();
    final ok = await widget.gateway.sendPoke();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('戳一戳失败：后端 AI 桥接当前未在线')),
      );
    }
  }

  Future<void> _openQuickActionsEditor() async {
    final updated = await showQuickActionsEditorSheet(
      context,
      initialActions: widget.activeProfile.quickActions,
    );
    if (updated == null || !mounted) return;
    final nextProfile = widget.activeProfile.copyWith(quickActions: updated);
    await widget.onUpsertProfile(nextProfile);
    await widget.gateway.updateRemoteProfile(quickActions: updated);
  }

  void _openCompanionSwitcher() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 10, 6),
              child: Row(
                children: [
                  const Text('切换 AI 伙伴 / 服务器', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PairingScreen(
                            onSave: (p) async {
                              await widget.onUpsertProfile(p);
                              if (mounted) Navigator.of(context).pop();
                            },
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('新增'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final prof in widget.profiles)
                    ListTile(
                      leading: YelingAvatar(
                        avatarBytes: prof.id == widget.activeProfile.id
                            ? widget.gateway.botAvatarBytes
                            : null,
                        fallbackText: prof.botName,
                        radius: 20,
                      ),
                      title: Text(prof.botName, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                        prof.isDemo
                            ? '本地离线体验模式 · 无需网关'
                            : '${prof.name} · ${prof.httpBaseUrl}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: prof.id == widget.activeProfile.id
                          ? Icon(Icons.check_circle, color: Theme.of(ctx).colorScheme.primary)
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        if (prof.id != widget.activeProfile.id) {
                          _hasMoreHistory = true;
                          widget.onSelectProfile(prof);
                        }
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _showMessageMenu(ChatMessage msg) {
    final imageSegs = msg.segments.where((s) => s.type == 'image').toList();
    final activeReactions = widget.gateway.reactionsFor(msg);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // QQ-style quick super-emoji reaction bar
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  for (final emoji in FaceCatalog.quickReactions)
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.gateway.toggleReaction(msg, emoji);
                        Navigator.pop(ctx);
                      },
                      child: Container(
                        width: 42,
                        height: 42,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: activeReactions.contains(emoji)
                              ? Theme.of(ctx).colorScheme.primary.withValues(alpha: 0.18)
                              : Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.06),
                          shape: BoxShape.circle,
                        ),
                        child: Text(emoji, style: const TextStyle(fontSize: 21)),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (imageSegs.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.bookmark_add_outlined),
                title: Text(imageSegs.length > 1 ? '保存图片到表情包 (${imageSegs.length})' : '存为表情包并命名'),
                onTap: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(ctx);
                  String customLabel = '';
                  if (imageSegs.length == 1 && mounted) {
                    final entered = await promptStickerNameDialog(
                      context,
                      initialName: imageSegs.first.effectiveStickerName,
                      title: '存为表情包 · 设置名称（可选）',
                    );
                    if (entered != null) customLabel = entered;
                  }
                  var saved = 0;
                  for (final seg in imageSegs) {
                    final added = await widget.gateway.addCustomStickerFromSegment(
                      seg,
                      label: imageSegs.length == 1 ? customLabel : '',
                    );
                    if (added != null) saved++;
                  }
                  if (!mounted) return;
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        saved > 0 ? '已保存到自定义表情包（共 $saved 张）' : '保存失败，请检查网络连接',
                      ),
                    ),
                  );
                },
              ),
            if (msg.onebotMsgId > 0)
              ListTile(
                leading: const Icon(Icons.reply),
                title: const Text('引用回复'),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _replyTarget = msg);
                },
              ),
            if (msg.plainText.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('复制文字'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: msg.plainText));
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制')),
                  );
                },
              ),
            if (msg.sendStatus == MessageSendStatus.failed)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('重新发送'),
                onTap: () {
                  Navigator.pop(ctx);
                  widget.gateway.sendSegments(
                    msg.segments,
                    replyToMsgId: msg.replyToMsgId,
                    retryClientMsgId: msg.clientMsgId,
                  );
                },
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
              title: const Text('删除本条消息（仅本地视图）', style: TextStyle(color: Colors.redAccent)),
              onTap: () {
                Navigator.pop(ctx);
                widget.gateway.deleteLocalMessage(msg);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusSubtitle() {
    final palette = YelingPaletteExtension.of(context);
    if (widget.gateway.isTyping) {
      return Text(
        '正在输入中…',
        style: TextStyle(fontSize: 12, color: palette.accent, fontWeight: FontWeight.w500),
      );
    }
    if (widget.activeProfile.isDemo) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            margin: const EdgeInsets.only(right: 5),
            decoration: BoxDecoration(color: palette.accent, shape: BoxShape.circle),
          ),
          Text(
            '本地演示模式 · 无需网关',
            style: TextStyle(
              fontSize: 11.5,
              color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
        ],
      );
    }
    final wsOk = widget.gateway.wsConnected;
    final obOk = widget.gateway.onebotConnected;
    final resuming = widget.gateway.isResuming;
    final dotColor = (wsOk && obOk)
        ? Colors.greenAccent.shade400
        : ((wsOk || resuming) ? Colors.amberAccent : Colors.redAccent);
    final label = (wsOk && obOk)
        ? '在线'
        : (wsOk
            ? '网关已连 · 等待家里后端'
            : (resuming ? '正在恢复连接…' : '正在连接网关…'));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          margin: const EdgeInsets.only(right: 5),
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
      ],
    );
  }

  String _formatRecSeconds(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final msgs = widget.gateway.messages;
    final botName = widget.activeProfile.botName;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final palette = YelingPaletteExtension.of(context);
    final barSurface = (isDark ? YelingTheme.cardDark : Colors.white).withValues(alpha: 0.84);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: AppBar(
              backgroundColor: barSurface,
              surfaceTintColor: Colors.transparent,
              titleSpacing: 12,
              title: Row(
                children: [
                  GestureDetector(
                    onTap: () => showBotAvatarSheet(context, widget.gateway, botName),
                    child: YelingAvatar(
                      avatarBytes: widget.gateway.botAvatarBytes,
                      fallbackText: botName,
                      radius: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.profiles.length > 1 ? _openCompanionSwitcher : null,
                      onDoubleTap: _triggerPoke,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  botName,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                              if (widget.profiles.length > 1)
                                Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 18,
                                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                                ),
                            ],
                          ),
                          _buildStatusSubtitle(),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: '搜索聊天记录',
                  onPressed: () {
                    setState(() {
                      _searchOpen = !_searchOpen;
                      if (!_searchOpen) {
                        _searchCtrl.clear();
                        _searchMatchIndices = [];
                      }
                    });
                  },
                  icon: Icon(_searchOpen ? Icons.search_off_rounded : Icons.search_rounded),
                ),
                IconButton(
                  tooltip: '戳一戳',
                  onPressed: _triggerPoke,
                  icon: const Icon(Icons.touch_app_outlined),
                ),
                IconButton(
                  tooltip: '设置与连接管理',
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SettingsScreen(
                          profiles: widget.profiles,
                          activeProfile: widget.activeProfile,
                          gateway: widget.gateway,
                          onSelectProfile: widget.onSelectProfile,
                          onUpsertProfile: widget.onUpsertProfile,
                          onDeleteProfile: widget.onDeleteProfile,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.tune_rounded),
                ),
              ],
            ),
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Column(
            children: [
              if (widget.activeProfile.isDemo || _searchOpen)
                SizedBox(height: MediaQuery.paddingOf(context).top + kToolbarHeight),
              if (widget.activeProfile.isDemo)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: palette.accent.withValues(alpha: isDark ? 0.16 : 0.10),
                    border: Border(
                      bottom: BorderSide(
                        color: palette.accent.withValues(alpha: 0.22),
                        width: 0.7,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.science_outlined, size: 16, color: palette.accent),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '本地体验模式 · 数据仅存本机',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () {
                          final nav = Navigator.of(context);
                          nav.push(
                            MaterialPageRoute(
                              builder: (_) => PairingScreen(
                                onSave: (p) async {
                                  await widget.onUpsertProfile(p);
                                  if (nav.mounted) nav.pop();
                                },
                              ),
                            ),
                          );
                        },
                        child: const Text('去配对连接', style: TextStyle(fontSize: 12.5)),
                      ),
                    ],
                  ),
                ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: _searchOpen
                    ? Container(
                        key: const ValueKey('search_bar_open'),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: isDark ? YelingTheme.cardDark : Colors.white,
                          border: Border(
                            bottom: BorderSide(
                              color: isDark ? Colors.white12 : Colors.black12,
                              width: 0.6,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                autofocus: true,
                                onChanged: _runChatSearch,
                                decoration: InputDecoration(
                                  hintText: '搜索聊天记录或表情名称…',
                                  isDense: true,
                                  prefixIcon: const Icon(Icons.search, size: 18),
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                  filled: true,
                                  fillColor: isDark
                                      ? Colors.white.withValues(alpha: 0.06)
                                      : Colors.black.withValues(alpha: 0.04),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(18),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                            ),
                            if (_searchCtrl.text.trim().isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Text(
                                _searchMatchIndices.isEmpty
                                    ? '0/0'
                                    : '${_searchCursor + 1}/${_searchMatchIndices.length}',
                                style: const TextStyle(fontSize: 12),
                              ),
                              IconButton(
                                tooltip: '上一条',
                                visualDensity: VisualDensity.compact,
                                onPressed: _searchMatchIndices.isEmpty ? null : () => _stepChatSearch(-1),
                                icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
                              ),
                              IconButton(
                                tooltip: '下一条',
                                visualDensity: VisualDensity.compact,
                                onPressed: _searchMatchIndices.isEmpty ? null : () => _stepChatSearch(1),
                                icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                              ),
                            ],
                          ],
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('search_bar_closed')),
              ),
              Expanded(
                child: Stack(
                  children: [
                    GestureDetector(
                      onTap: () {
                        FocusScope.of(context).unfocus();
                        if (_showFaceDrawer || _showToolsDrawer) {
                          setState(() {
                            _showFaceDrawer = false;
                            _showToolsDrawer = false;
                          });
                        }
                      },
                      child: msgs.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.only(top: kToolbarHeight),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    YelingAvatar(
                                      avatarBytes: widget.gateway.botAvatarBytes,
                                      fallbackText: botName,
                                      radius: 34,
                                    ),
                                    const SizedBox(height: 12),
                                    Text('和 $botName 打个招呼吧 ~', style: const TextStyle(fontSize: 15.5)),
                                    const SizedBox(height: 10),
                                    FilledButton.tonal(
                                      onPressed: () => _sendText('你好呀'),
                                      child: const Text('发送「你好呀」'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollCtrl,
                              reverse: true,
                              physics: const BouncingScrollPhysics(
                                parent: AlwaysScrollableScrollPhysics(),
                              ),
                              padding: EdgeInsets.only(
                                top: (widget.activeProfile.isDemo || _searchOpen)
                                    ? 8
                                    : MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
                                bottom: 14,
                              ),
                              itemCount: msgs.length + 1,
                              itemBuilder: (context, index) {
                                if (index == msgs.length) {
                                  if (!_hasMoreHistory || widget.activeProfile.isDemo) {
                                    return const SizedBox(height: 8);
                                  }
                                  return Center(
                                    child: TextButton(
                                      onPressed: _loadingHistory ? null : _loadOlderHistory,
                                      child: Text(
                                        _loadingHistory ? '正在加载更早记录…' : '加载更早聊天记录',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  );
                                }
                                final msgIdx = msgs.length - 1 - index;
                                final msg = msgs[msgIdx];
                                final prev = msgIdx > 0 ? msgs[msgIdx - 1] : null;
                                final showDivider = shouldShowTimeDivider(prev, msg);
                                final compact = isCompactBurstContinuation(prev, msg);
                                final ref = widget.gateway.findByOnebotId(msg.replyToMsgId);

                                final isHighlighted =
                                    (_highlightMsgId != null && _highlightMsgId == msg.onebotMsgId) ||
                                    (_highlightStableKey != null && _highlightStableKey == msg.stableKey);

                                final bubble = MessageBubble(
                                  message: msg,
                                  gateway: widget.gateway,
                                  quotedMessage: ref,
                                  highlighted: isHighlighted,
                                  showHeader: !compact && !showDivider,
                                  showAvatar: !compact,
                                  compactTop: compact,
                                  reactions: widget.gateway.reactionsFor(msg),
                                  onReactionTap: (emoji) => widget.gateway.toggleReaction(msg, emoji),
                                  onQuoteTap: ref != null ? () => _scrollToOnebotId(ref.onebotMsgId) : null,
                                  onLongPress: () => _showMessageMenu(msg),
                                  onAvatarDoubleTap: _triggerPoke,
                                  onSwipeReply: msg.onebotMsgId > 0
                                      ? () => setState(() => _replyTarget = msg)
                                      : null,
                                  onRetry: () => widget.gateway.sendSegments(
                                    msg.segments,
                                    replyToMsgId: msg.replyToMsgId,
                                    retryClientMsgId: msg.clientMsgId,
                                  ),
                                );

                                if (!showDivider) return bubble;
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    MessageTimeDivider(
                                      label: formatMessageTimeDivider(msg.createdAt),
                                    ),
                                    bubble,
                                  ],
                                );
                              },
                            ),
                    ),
                    Positioned(
                      top: (widget.activeProfile.isDemo || _searchOpen)
                          ? 8
                          : MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
                      left: 12,
                      right: 12,
                      child: IgnorePointer(
                        ignoring: _activeBanner == null,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          reverseDuration: const Duration(milliseconds: 200),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, anim) => SlideTransition(
                            position: Tween<Offset>(
                              begin: const Offset(0, -1.1),
                              end: Offset.zero,
                            ).animate(anim),
                            child: FadeTransition(opacity: anim, child: child),
                          ),
                          child: _activeBanner == null
                              ? const SizedBox.shrink(key: ValueKey('banner_none'))
                              : Material(
                                  key: ValueKey('banner_${_activeBanner!.title}_${_activeBanner!.body}'),
                                  elevation: 6,
                                  color: isDark ? const Color(0xFF232838) : Colors.white,
                                  borderRadius: BorderRadius.circular(16),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(16),
                                    onTap: () {
                                      setState(() => _activeBanner = null);
                                      _scrollToBottom();
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      child: Row(
                                        children: [
                                          YelingAvatar(
                                            avatarBytes: widget.gateway.botAvatarBytes,
                                            fallbackText: botName,
                                            radius: 18,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Row(
                                                  children: [
                                                    Flexible(
                                                      child: Text(
                                                        _activeBanner!.title,
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: const TextStyle(
                                                          fontSize: 13.5,
                                                          fontWeight: FontWeight.bold,
                                                        ),
                                                      ),
                                                    ),
                                                    if (_activeBanner!.isProactive) ...[
                                                      const SizedBox(width: 6),
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                        decoration: BoxDecoration(
                                                          color: palette.accent.withValues(alpha: 0.16),
                                                          borderRadius: BorderRadius.circular(6),
                                                        ),
                                                        child: Text(
                                                          '主动推送',
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            color: palette.accent,
                                                            fontWeight: FontWeight.w600,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  _activeBanner!.body,
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.78),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          IconButton(
                                            visualDensity: VisualDensity.compact,
                                            onPressed: () => setState(() => _activeBanner = null),
                                            icon: const Icon(Icons.close, size: 17),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 16,
                      bottom: 14,
                      child: IgnorePointer(
                        ignoring: !_showScrollToBottom,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          reverseDuration: const Duration(milliseconds: 180),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, anim) => SlideTransition(
                            position: Tween<Offset>(
                              begin: const Offset(0, 0.8),
                              end: Offset.zero,
                            ).animate(anim),
                            child: FadeTransition(opacity: anim, child: child),
                          ),
                          child: !_showScrollToBottom
                              ? const SizedBox.shrink(key: ValueKey('scroll_btn_hidden'))
                              : (_unreadWhileScrolledUp > 0
                                  ? FilledButton.tonalIcon(
                                      key: const ValueKey('scroll_btn_unread'),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: palette.cardSurface,
                                        foregroundColor: palette.accent,
                                        elevation: 3,
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                      ),
                                      onPressed: () => _scrollToBottom(),
                                      icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                                      label: Text(
                                        '${_unreadWhileScrolledUp > 99 ? '99+' : _unreadWhileScrolledUp} 条新消息',
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                      ),
                                    )
                                  : FloatingActionButton.small(
                                      key: const ValueKey('scroll_btn_plain'),
                                      heroTag: 'scroll_bottom',
                                      backgroundColor: palette.cardSurface,
                                      foregroundColor: palette.accent,
                                      onPressed: () => _scrollToBottom(),
                                      child: const Icon(Icons.keyboard_arrow_down_rounded),
                                    )),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_uploading) const LinearProgressIndicator(minHeight: 2),
              AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: _recording
                    ? Container(
                        width: double.infinity,
                        color: (_cancelRecordArmed ? Colors.redAccent : palette.accent).withValues(alpha: 0.14),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _cancelRecordArmed ? Icons.delete_outline : Icons.graphic_eq,
                              size: 18,
                              color: _cancelRecordArmed ? Colors.redAccent : palette.accent,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _cancelRecordArmed
                                  ? '松手取消发送'
                                  : '录音中 ${_formatRecSeconds(_recordingSeconds)} · 上滑取消',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: _cancelRecordArmed ? Colors.redAccent : palette.accent,
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: _replyTarget != null
                    ? Container(
                        color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.05),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Row(
                          children: [
                            Icon(Icons.reply, size: 16, color: palette.accent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '引用 ${_replyTarget!.senderName}: ${_replyTarget!.quotePreview}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => setState(() => _replyTarget = null),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              _buildCandidateStickerStrip(),
              _buildComposer(),
              ClipRect(
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    reverseDuration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, anim) => SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 1),
                        end: Offset.zero,
                      ).animate(anim),
                      child: FadeTransition(opacity: anim, child: child),
                    ),
                    child: _showFaceDrawer
                        ? KeyedSubtree(key: const ValueKey('drawer_face'), child: _buildFaceDrawer())
                        : _showToolsDrawer
                            ? KeyedSubtree(key: const ValueKey('drawer_tools'), child: _buildToolsDrawer())
                            : const SizedBox.shrink(key: ValueKey('drawer_none')),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildComposer() {
    final palette = YelingPaletteExtension.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor = (isDark ? YelingTheme.cardDark : Colors.white).withValues(alpha: 0.92);

    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          color: surfaceColor,
          child: SafeArea(
            top: false,
            bottom: !_showFaceDrawer && !_showToolsDrawer,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: isDark ? Colors.white12 : Colors.black12, width: 0.6),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                    icon: Icon(_voiceMode ? Icons.keyboard_outlined : Icons.mic_none_rounded),
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      setState(() {
                        _voiceMode = !_voiceMode;
                        _showFaceDrawer = false;
                        _showToolsDrawer = false;
                      });
                    },
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _voiceMode
                        ? GestureDetector(
                            onLongPressStart: _isMobile ? (_) => _startRecording() : null,
                            onLongPressMoveUpdate: _isMobile
                                ? (details) {
                                    final armed = details.localOffsetFromOrigin.dy < -42;
                                    if (armed != _cancelRecordArmed) {
                                      HapticFeedback.selectionClick();
                                      setState(() => _cancelRecordArmed = armed);
                                    }
                                  }
                                : null,
                            onLongPressEnd: _isMobile
                                ? (_) => _finishRecording(cancel: _cancelRecordArmed)
                                : null,
                            child: FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(44),
                                backgroundColor: _recording
                                    ? (_cancelRecordArmed ? Colors.redAccent : palette.accent)
                                    : null,
                                foregroundColor: _recording ? Colors.white : null,
                              ),
                              onPressed: _toggleRecording,
                              icon: Icon(_recording ? Icons.stop_rounded : Icons.mic_rounded),
                              label: Text(
                                _recording
                                    ? (_cancelRecordArmed ? '松手取消' : '点击发送 (${_formatRecSeconds(_recordingSeconds)})')
                                    : (_isMobile ? '按住说话 / 点击录音' : '点击开始录制语音'),
                              ),
                            ),
                          )
                        : TextField(
                            controller: _inputCtrl,
                            focusNode: _inputFocusNode,
                            minLines: 1,
                            maxLines: 5,
                            textInputAction: _isDesktop ? TextInputAction.newline : TextInputAction.send,
                            contentInsertionConfiguration: ContentInsertionConfiguration(
                              allowedMimeTypes: const [
                                'image/gif',
                                'image/webp',
                                'image/png',
                                'image/jpeg',
                                'image/*',
                              ],
                              onContentInserted: _handleKeyboardInsertedContent,
                            ),
                            onTap: () {
                              if (_showFaceDrawer || _showToolsDrawer) {
                                setState(() {
                                  _showFaceDrawer = false;
                                  _showToolsDrawer = false;
                                });
                              }
                            },
                            onSubmitted: _isDesktop ? null : (_) => _sendText(),
                            decoration: InputDecoration(
                              hintText: _isDesktop
                                  ? '跟 ${widget.activeProfile.botName} 说点什么… (Enter 发送 / Shift+Enter 换行)'
                                  : '跟 ${widget.activeProfile.botName} 说点什么…',
                              isDense: true,
                              filled: true,
                              fillColor: isDark
                                  ? Colors.white.withValues(alpha: 0.06)
                                  : Colors.black.withValues(alpha: 0.04),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(22),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                    icon: const Icon(Icons.emoji_emotions_outlined),
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      setState(() {
                        _showFaceDrawer = !_showFaceDrawer;
                        _showToolsDrawer = false;
                        _voiceMode = false;
                      });
                    },
                  ),
                  const SizedBox(width: 2),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 140),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    transitionBuilder: (child, anim) =>
                        FadeTransition(opacity: anim, child: ScaleTransition(scale: anim, child: child)),
                    child: (!_voiceMode && _hasDraftText)
                        ? Padding(
                            key: const ValueKey('composer_send_btn'),
                            padding: const EdgeInsets.only(bottom: 1),
                            child: SizedBox(
                              height: 34,
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: palette.accent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 13),
                                  minimumSize: const Size(52, 34),
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                onPressed: () => _sendText(),
                                child: const Text(
                                  '发送',
                                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          )
                        : IconButton(
                            key: const ValueKey('composer_plus_btn'),
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
                            icon: const Icon(Icons.add_circle_outline),
                            onPressed: () {
                              FocusScope.of(context).unfocus();
                              setState(() {
                                _showToolsDrawer = !_showToolsDrawer;
                                _showFaceDrawer = false;
                              });
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCandidateStickerStrip() {
    final show = !_voiceMode && _candidateStickers.isNotEmpty;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClipRect(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 160),
          reverseDuration: const Duration(milliseconds: 140),
          transitionBuilder: (child, anim) => SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).animate(anim),
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: !show
              ? const SizedBox.shrink(key: ValueKey('candidate_strip_empty'))
              : Container(
                  key: const ValueKey('candidate_strip_active'),
                  height: 82,
                  decoration: BoxDecoration(
                    color: (isDark ? YelingTheme.cardDark : Colors.white).withValues(alpha: 0.94),
                    border: Border(
                      top: BorderSide(color: isDark ? Colors.white12 : Colors.black12, width: 0.6),
                    ),
                  ),
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    itemCount: _candidateStickers.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      final sticker = _candidateStickers[idx];
                      return _CandidateStickerTile(
                        gateway: widget.gateway,
                        sticker: sticker,
                        onTap: () => _sendCandidateSticker(sticker),
                      );
                    },
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildFaceDrawer() {
    final palette = YelingPaletteExtension.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final filteredFaces = FaceCatalog.byCategory(_selectedFaceCategory);
    return SafeArea(
      top: false,
      child: DefaultTabController(
        length: 2,
        child: Container(
          height: 256,
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: isDark ? Colors.white12 : Colors.black12, width: 0.6),
            ),
          ),
          child: Column(
            children: [
              TabBar(
                isScrollable: false,
                labelColor: palette.accent,
                indicatorColor: palette.accent,
                labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                tabs: const [
                  Tab(height: 36, text: '系统表情'),
                  Tab(height: 36, text: '自定义表情包'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    Column(
                      children: [
                        SizedBox(
                          height: 34,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            children: [
                              for (final cat in FaceCatalog.categories)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    label: Text(cat, style: const TextStyle(fontSize: 11.5)),
                                    selected: _selectedFaceCategory == cat,
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    onSelected: (_) => setState(() => _selectedFaceCategory = cat),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (FaceCatalog.recentFaces.isNotEmpty)
                          SizedBox(
                            height: 40,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                              children: [
                                Center(
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: Text(
                                      '最近',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55),
                                      ),
                                    ),
                                  ),
                                ),
                                for (final face in FaceCatalog.recentFaces)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      label: Text('${face.emoji} ${face.name}', style: const TextStyle(fontSize: 11.5)),
                                      onPressed: () {
                                        _inputCtrl.text = '${_inputCtrl.text}[表情:${face.name}]';
                                        _inputCtrl.selection = TextSelection.collapsed(
                                          offset: _inputCtrl.text.length,
                                        );
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        Expanded(
                          child: GridView.builder(
                            padding: const EdgeInsets.all(10),
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: wide ? 10 : 6,
                              mainAxisSpacing: 6,
                              crossAxisSpacing: 6,
                            ),
                            itemCount: filteredFaces.length,
                            itemBuilder: (_, i) {
                              final face = filteredFaces[i];
                              return InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () {
                                  FaceCatalog.recordRecent(face.id);
                                  _inputCtrl.text = '${_inputCtrl.text}[表情:${face.name}]';
                                  _inputCtrl.selection = TextSelection.collapsed(
                                    offset: _inputCtrl.text.length,
                                  );
                                  setState(() {});
                                },
                                onLongPress: () async {
                                  FaceCatalog.recordRecent(face.id);
                                  final replyId = _replyTarget?.onebotMsgId;
                                  setState(() {
                                    _replyTarget = null;
                                    _showFaceDrawer = false;
                                  });
                                  await widget.gateway.sendSegments(
                                    [MessageSegment(type: 'face', faceId: face.id, faceName: face.name)],
                                    replyToMsgId: replyId != null && replyId > 0 ? replyId : null,
                                  );
                                  WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
                                },
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(face.emoji, style: const TextStyle(fontSize: 22)),
                                    Text(
                                      face.name,
                                      style: const TextStyle(fontSize: 10),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                    CustomStickerGrid(
                      client: widget.gateway,
                      crossAxisCount: wide ? 8 : 5,
                      onSelectSticker: (sticker) async {
                        final messenger = ScaffoldMessenger.of(context);
                        final replyId = _replyTarget?.onebotMsgId;
                        final ok = await widget.gateway.sendCustomSticker(
                          sticker,
                          replyToMsgId: replyId != null && replyId > 0 ? replyId : null,
                        );
                        if (!mounted) return;
                        if (ok) {
                          setState(() => _replyTarget = null);
                        } else {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('表情包发送失败，请检查网络或文件')),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolsDrawer() {
    final palette = YelingPaletteExtension.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final quickActions = widget.activeProfile.quickActions;

    final actions = <({IconData icon, String label, VoidCallback onTap})>[
      (icon: Icons.photo_library_outlined, label: '发图片', onTap: () => _pickAndSendImage(ImageSource.gallery)),
      if (_isMobile)
        (icon: Icons.camera_alt_outlined, label: '拍一张', onTap: () => _pickAndSendImage(ImageSource.camera)),
      (icon: Icons.attach_file, label: '传文件', onTap: _pickAndSendFile),
      (icon: Icons.touch_app_outlined, label: '戳一戳', onTap: _triggerPoke),
      (
        icon: Icons.notifications_active_outlined,
        label: '主动推送测试',
        onTap: () => showProactivePushTestSheet(context, widget.gateway),
      ),
      for (final qa in quickActions)
        (icon: qa.iconData, label: qa.label, onTap: () => _sendText(qa.command)),
      (icon: Icons.edit_note_outlined, label: '编辑指令', onTap: _openQuickActionsEditor),
    ];

    return SafeArea(
      top: false,
      child: SizedBox(
        height: 205,
        child: GridView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.05,
          ),
          itemCount: actions.length,
          itemBuilder: (_, i) {
            final item = actions[i];
            return InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: item.onTap,
              child: Container(
                decoration: BoxDecoration(
                  color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(item.icon, size: 24, color: palette.accent),
                    const SizedBox(height: 5),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CandidateStickerTile extends StatefulWidget {
  const _CandidateStickerTile({
    required this.gateway,
    required this.sticker,
    required this.onTap,
  });

  final GatewayClient gateway;
  final CustomSticker sticker;
  final VoidCallback onTap;

  @override
  State<_CandidateStickerTile> createState() => _CandidateStickerTileState();
}

class _CandidateStickerTileState extends State<_CandidateStickerTile> {
  late Future<File?> _fileFuture;

  @override
  void initState() {
    super.initState();
    _fileFuture = widget.gateway.ensureStickerFile(widget.sticker);
  }

  @override
  void didUpdateWidget(covariant _CandidateStickerTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sticker.id != widget.sticker.id ||
        oldWidget.sticker.mediaId != widget.sticker.mediaId ||
        oldWidget.sticker.localPath != widget.sticker.localPath) {
      _fileFuture = widget.gateway.ensureStickerFile(widget.sticker);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tag = widget.sticker.semanticName.isNotEmpty
        ? widget.sticker.semanticName
        : widget.sticker.displayLabel;
    return Material(
      color: isDark ? const Color(0xFF1F2433) : const Color(0xFFF3F4F8),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: widget.onTap,
        child: Container(
          width: 66,
          padding: const EdgeInsets.all(4),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.only(bottom: tag.isNotEmpty ? 14 : 0),
                child: FutureBuilder<File?>(
                  future: _fileFuture,
                  builder: (context, snap) {
                    final f = snap.data;
                    if (f == null || !f.existsSync()) {
                      return const Center(child: Icon(Icons.emoji_emotions_outlined, size: 20));
                    }
                    return Image.file(f, fit: BoxFit.contain, gaplessPlayback: true);
                  },
                ),
              ),
              if (tag.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Text(
                    tag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 9.5,
                      color: isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
