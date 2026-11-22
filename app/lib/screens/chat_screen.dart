import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../models/chat_message.dart';
import '../models/server_profile.dart';
import '../services/face_catalog.dart';
import '../services/gateway_client.dart';
import '../theme/yeling_theme.dart';
import '../widgets/custom_sticker_sheet.dart';
import '../widgets/message_bubble.dart';
import '../widgets/yeling_avatar.dart';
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

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocusNode = FocusNode(onKeyEvent: _handleComposerKeyEvent);
  final ScrollController _scrollCtrl = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  final AudioRecorder _recorder = AudioRecorder();

  bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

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
  int _lastMsgCount = 0;
  ChatMessage? _replyTarget;
  int? _highlightMsgId;

  bool _showFaceDrawer = false;
  bool _showToolsDrawer = false;
  bool _voiceMode = false;
  bool _recording = false;
  bool _uploading = false;
  bool _loadingHistory = false;
  String? _recordingPath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.gateway.addListener(_onGatewayUpdate);
    _pokeSub = widget.gateway.onPoke.listen((text) {
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
    });
    _lastMsgCount = widget.gateway.messages.length;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.gateway.removeListener(_onGatewayUpdate);
    _pokeSub?.cancel();
    _inputCtrl.dispose();
    _inputFocusNode.dispose();
    _scrollCtrl.dispose();
    _recorder.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.gateway.setAppForeground(true);
    } else if (shouldReportBackgroundLifecycle(state, isDesktop: _isDesktop)) {
      widget.gateway.setAppForeground(false);
    }
  }

  void _onGatewayUpdate() {
    if (!mounted) return;
    final count = widget.gateway.messages.length;
    final grew = count > _lastMsgCount;
    _lastMsgCount = count;
    setState(() {});
    if (grew) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  void _scrollToBottom({bool jump = false}) {
    if (!_scrollCtrl.hasClients) return;
    final max = _scrollCtrl.position.maxScrollExtent;
    if (jump) {
      _scrollCtrl.jumpTo(max);
    } else {
      _scrollCtrl.animateTo(
        max,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  void _scrollToOnebotId(int onebotMsgId) {
    final idx = widget.gateway.messages.indexWhere((m) => m.onebotMsgId == onebotMsgId);
    if (idx == -1 || !_scrollCtrl.hasClients) return;
    final estOffset = (idx / widget.gateway.messages.length) * _scrollCtrl.position.maxScrollExtent;
    _scrollCtrl.animateTo(
      estOffset.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOut,
    );
    setState(() => _highlightMsgId = onebotMsgId);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _highlightMsgId == onebotMsgId) {
        setState(() => _highlightMsgId = null);
      }
    });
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
        : {'.wav', '.mp3', '.ogg', '.m4a'}.contains(ext)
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
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _toggleRecording() async {
    try {
      if (_recording) {
        final path = await _recorder.stop();
        if (mounted) setState(() => _recording = false);
        final target = path ?? _recordingPath;
        if (target != null && File(target).existsSync()) {
          await _uploadAndSend(File(target), kind: 'record');
        }
        return;
      }

      final ok = await _recorder.hasPermission();
      if (!ok) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请授予麦克风权限后再发送语音')),
        );
        return;
      }
      final tmpDir = await getTemporaryDirectory();
      final outPath = p.join(tmpDir.path, 'voice_${DateTime.now().millisecondsSinceEpoch}.wav');
      await _recorder.start(const RecordConfig(encoder: AudioEncoder.wav), path: outPath);
      if (!mounted) return;
      setState(() {
        _recording = true;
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

  Future<void> _triggerPoke() async {
    HapticFeedback.lightImpact();
    final ok = await widget.gateway.sendPoke();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('戳一戳失败：AstrBot 当前未连接')),
      );
    }
  }

  void _showMessageMenu(ChatMessage msg) {
    final imageSegs = msg.segments.where((s) => s.type == 'image').toList();
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (imageSegs.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.bookmark_add_outlined),
                title: Text(imageSegs.length > 1 ? '保存图片到表情包 (${imageSegs.length})' : '存为表情包'),
                onTap: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(ctx);
                  var saved = 0;
                  for (final seg in imageSegs) {
                    final added = await widget.gateway.addCustomStickerFromSegment(seg);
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
          ],
        ),
      ),
    );
  }

  Widget _buildStatusSubtitle() {
    if (widget.gateway.isTyping) {
      return const Text(
        '正在输入中…',
        style: TextStyle(fontSize: 12, color: YelingTheme.softCrimson),
      );
    }
    final wsOk = widget.gateway.wsConnected;
    final obOk = widget.gateway.onebotConnected;
    final dotColor = (wsOk && obOk)
        ? Colors.greenAccent
        : (wsOk ? Colors.amberAccent : Colors.redAccent);
    final label = (wsOk && obOk)
        ? 'AstrBot 在线'
        : (wsOk ? '网关已连 · 等待 AstrBot' : '重连网关中…');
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
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.68),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final msgs = widget.gateway.messages;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: Row(
          children: [
            GestureDetector(
              onTap: () => showBotAvatarSheet(
                context,
                widget.gateway,
                widget.activeProfile.botName,
              ),
              child: YelingAvatar(
                avatarBytes: widget.gateway.botAvatarBytes,
                fallbackText: widget.activeProfile.botName,
                radius: 17,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: _triggerPoke,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.activeProfile.botName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    _buildStatusSubtitle(),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '戳一戳',
            onPressed: _triggerPoke,
            icon: const Icon(Icons.touch_app_outlined),
          ),
          IconButton(
            tooltip: '配置与朋友分享',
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
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Column(
            children: [
          Expanded(
            child: msgs.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('和夜绫打个招呼吧 ~', style: TextStyle(fontSize: 15)),
                        const SizedBox(height: 10),
                        OutlinedButton(
                          onPressed: () => _sendText('在吗'),
                          child: const Text('发送「在吗」'),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.only(top: 6, bottom: 10),
                    itemCount: msgs.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Center(
                          child: TextButton(
                            onPressed: _loadingHistory
                                ? null
                                : () async {
                                    setState(() => _loadingHistory = true);
                                    await widget.gateway.loadOlderHistory();
                                    if (mounted) setState(() => _loadingHistory = false);
                                  },
                            child: Text(
                              _loadingHistory ? '加载中…' : '点击加载更早聊天记录',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        );
                      }
                      final msg = msgs[index - 1];
                      final ref = widget.gateway.findByOnebotId(msg.replyToMsgId);
                      return MessageBubble(
                        message: msg,
                        gateway: widget.gateway,
                        quotedMessage: ref,
                        highlighted: _highlightMsgId != null && _highlightMsgId == msg.onebotMsgId,
                        onQuoteTap: ref != null ? () => _scrollToOnebotId(ref.onebotMsgId) : null,
                        onLongPress: () => _showMessageMenu(msg),
                        onAvatarDoubleTap: _triggerPoke,
                        onRetry: () => widget.gateway.sendSegments(
                          msg.segments,
                          replyToMsgId: msg.replyToMsgId,
                          retryClientMsgId: msg.clientMsgId,
                        ),
                      );
                    },
                  ),
          ),
          if (_uploading) const LinearProgressIndicator(minHeight: 2),
          if (_replyTarget != null)
            Container(
              color: Colors.black26,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.reply, size: 16, color: YelingTheme.softCrimson),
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
            ),
          _buildComposer(),
          if (_showFaceDrawer) _buildFaceDrawer(),
          if (_showToolsDrawer) _buildToolsDrawer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildComposer() {
    final palette = YelingPaletteExtension.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SafeArea(
      top: false,
      bottom: !_showFaceDrawer && !_showToolsDrawer,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: isDark ? Colors.white12 : Colors.black12),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              icon: Icon(_voiceMode ? Icons.keyboard_outlined : Icons.mic_none),
              onPressed: () => setState(() {
                _voiceMode = !_voiceMode;
                _showFaceDrawer = false;
                _showToolsDrawer = false;
              }),
            ),
            Expanded(
              child: _voiceMode
                  ? FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        backgroundColor: _recording ? palette.accent : null,
                      ),
                      onPressed: _toggleRecording,
                      icon: Icon(_recording ? Icons.stop : Icons.mic),
                      label: Text(_recording ? '点击结束并发送语音…' : '点击开始录制语音'),
                    )
                  : TextField(
                      controller: _inputCtrl,
                      focusNode: _inputFocusNode,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: _isDesktop ? TextInputAction.newline : TextInputAction.send,
                      onSubmitted: _isDesktop ? null : (_) => _sendText(),
                      decoration: InputDecoration(
                        hintText: _isDesktop
                            ? '跟 ${widget.activeProfile.botName} 说点什么… (Enter 发送 / Shift+Enter 换行)'
                            : '跟 ${widget.activeProfile.botName} 说点什么…',
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                    ),
            ),
            IconButton(
              icon: const Icon(Icons.emoji_emotions_outlined),
              onPressed: () => setState(() {
                _showFaceDrawer = !_showFaceDrawer;
                _showToolsDrawer = false;
                _voiceMode = false;
              }),
            ),
            if (!_voiceMode)
              IconButton(
                icon: Icon(Icons.send_rounded, color: palette.accent),
                onPressed: () => _sendText(),
              ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline),
              onPressed: () => setState(() {
                _showToolsDrawer = !_showToolsDrawer;
                _showFaceDrawer = false;
              }),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFaceDrawer() {
    final palette = YelingPaletteExtension.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final wide = MediaQuery.sizeOf(context).width >= 680;
    return SafeArea(
      top: false,
      child: DefaultTabController(
        length: 2,
        child: Container(
          height: 236,
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: isDark ? Colors.white12 : Colors.black12),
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
                    GridView.builder(
                      padding: const EdgeInsets.all(10),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: wide ? 10 : 6,
                        mainAxisSpacing: 6,
                        crossAxisSpacing: 6,
                      ),
                      itemCount: FaceCatalog.items.length,
                      itemBuilder: (_, i) {
                        final face = FaceCatalog.items[i];
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            _inputCtrl.text = '${_inputCtrl.text}[表情:${face.name}]';
                            _inputCtrl.selection = TextSelection.collapsed(
                              offset: _inputCtrl.text.length,
                            );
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
    final actions = <({IconData icon, String label, VoidCallback onTap})>[
      (icon: Icons.photo_library_outlined, label: '发图片', onTap: () => _pickAndSendImage(ImageSource.gallery)),
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS))
        (icon: Icons.camera_alt_outlined, label: '拍一张', onTap: () => _pickAndSendImage(ImageSource.camera)),
      (icon: Icons.attach_file, label: '传文件', onTap: _pickAndSendFile),
      (icon: Icons.touch_app_outlined, label: '戳一戳', onTap: _triggerPoke),
      (icon: Icons.today_outlined, label: '今天课表', onTap: () => _sendText('/课表 今天')),
      (icon: Icons.calendar_view_week_outlined, label: '本周课表', onTap: () => _sendText('/课表 本周')),
      (icon: Icons.next_week_outlined, label: '下周课表', onTap: () => _sendText('/课表 下周')),
      (icon: Icons.event_busy_outlined, label: '停课列表', onTap: () => _sendText('/课表 停课列表')),
    ];
    return SafeArea(
      top: false,
      child: SizedBox(
        height: 185,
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
              borderRadius: BorderRadius.circular(12),
              onTap: item.onTap,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(item.icon, size: 24, color: YelingTheme.softCrimson),
                    const SizedBox(height: 5),
                    Text(item.label, style: const TextStyle(fontSize: 12)),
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
