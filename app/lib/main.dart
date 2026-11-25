import 'package:flutter/material.dart';

import 'models/server_profile.dart';
import 'screens/chat_screen.dart';
import 'screens/pairing_screen.dart';
import 'services/gateway_client.dart';
import 'services/local_store.dart';
import 'services/notification_service.dart';
import 'theme/yeling_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.instance.init();
  final store = await LocalStore.open();
  runApp(AstrChatApp(store: store));
}

typedef YelingApp = AstrChatApp;

class AstrChatApp extends StatefulWidget {
  const AstrChatApp({super.key, required this.store});

  final LocalStore store;

  @override
  State<AstrChatApp> createState() => _AstrChatAppState();
}

class _AstrChatAppState extends State<AstrChatApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  late final GatewayClient _gateway;
  late final YelingThemeController _themeCtrl;
  List<ServerProfile> _profiles = [];
  ServerProfile? _active;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gateway = GatewayClient(
      store: widget.store,
      onProfileSynced: _handleSyncedProfile,
    );
    _themeCtrl = YelingThemeController(widget.store);
    _profiles = widget.store.loadProfiles();
    final savedActiveId = widget.store.loadActiveProfileId();
    if (_profiles.isNotEmpty) {
      _active = _profiles.firstWhere(
        (p) => p.id == savedActiveId,
        orElse: () => _profiles.first,
      );
      _gateway.activateProfile(_active!);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gateway.dispose();
    _themeCtrl.dispose();
    super.dispose();
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;
    final raw = uri.toString();
    final parsed = ServerProfile.tryParsePairing(raw);
    if (parsed != null) {
      _promptImportDeepLink(parsed);
      return true;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'astrchat' || scheme == 'yeling' || scheme == 'yelingchat') {
      // Handle wake-up links from Bark/ntfy (e.g. astrchat://open) cleanly without pushing an unknown route.
      _gateway.setAppForeground(true);
      return true;
    }
    return false;
  }

  void _promptImportDeepLink(ServerProfile incoming) {
    final ctx = _navKey.currentContext;
    if (ctx == null) {
      _upsertProfile(incoming);
      return;
    }
    showDialog<void>(
      context: ctx,
      builder: (dlg) => AlertDialog(
        title: const Text('导入网关配对链接'),
        content: Text(
          '是否导入并切换到「${incoming.botName}」？\n地址：${incoming.httpBaseUrl}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dlg), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              Navigator.pop(dlg);
              _upsertProfile(incoming);
            },
            child: const Text('导入并连接'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleSyncedProfile(ServerProfile updated) async {
    final idx = _profiles.indexWhere((p) => p.id == updated.id);
    if (idx == -1) return;
    final nextList = List<ServerProfile>.from(_profiles);
    nextList[idx] = updated;
    await widget.store.saveProfiles(nextList);
    if (!mounted) return;
    setState(() {
      _profiles = nextList;
      if (_active?.id == updated.id) {
        _active = updated;
      }
    });
  }

  Future<void> _selectProfile(ServerProfile profile) async {
    await widget.store.saveActiveProfileId(profile.id);
    setState(() => _active = profile);
    await _gateway.activateProfile(profile);
  }

  Future<void> _upsertProfile(ServerProfile profile) async {
    final idx = _profiles.indexWhere((p) => p.id == profile.id);
    final updated = List<ServerProfile>.from(_profiles);
    if (idx == -1) {
      updated.add(profile);
    } else {
      updated[idx] = profile;
    }
    await widget.store.saveProfiles(updated);
    await widget.store.saveActiveProfileId(profile.id);
    setState(() {
      _profiles = updated;
      _active = profile;
    });
    await _gateway.activateProfile(profile);
  }

  Future<void> _deleteProfile(String profileId) async {
    final updated = _profiles.where((p) => p.id != profileId).toList();
    await widget.store.saveProfiles(updated);
    await widget.store.deleteProfileData(profileId);
    final next = updated.isNotEmpty ? updated.first : null;
    await widget.store.saveActiveProfileId(next?.id);
    setState(() {
      _profiles = updated;
      _active = next;
    });
    if (next != null) {
      await _gateway.activateProfile(next);
    } else {
      await _gateway.disconnect();
    }
  }

  @override
  Widget build(BuildContext context) {
    return YelingThemeScope(
      controller: _themeCtrl,
      child: AnimatedBuilder(
        animation: _themeCtrl,
        builder: (context, _) {
          final cfg = _themeCtrl.value;
          return MaterialApp(
            navigatorKey: _navKey,
            title: _active?.botName.isNotEmpty == true ? _active!.botName : 'AstrChat',
            debugShowCheckedModeBanner: false,
            theme: YelingTheme.lightTheme(cfg),
            darkTheme: YelingTheme.darkTheme(cfg),
            themeMode: cfg.mode.toFlutterThemeMode(),
            home: _active == null
                ? PairingScreen(
                    onSave: _upsertProfile,
                    onEnterDemo: () => _upsertProfile(ServerProfile.demo()),
                  )
                : ChatScreen(
                    profiles: _profiles,
                    activeProfile: _active!,
                    gateway: _gateway,
                    onSelectProfile: _selectProfile,
                    onUpsertProfile: _upsertProfile,
                    onDeleteProfile: _deleteProfile,
                  ),
          );
        },
      ),
    );
  }
}
