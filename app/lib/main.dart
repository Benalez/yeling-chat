import 'package:flutter/material.dart';

import 'models/server_profile.dart';
import 'screens/chat_screen.dart';
import 'screens/pairing_screen.dart';
import 'services/gateway_client.dart';
import 'services/local_store.dart';
import 'theme/yeling_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await LocalStore.open();
  runApp(YelingApp(store: store));
}

class YelingApp extends StatefulWidget {
  const YelingApp({super.key, required this.store});

  final LocalStore store;

  @override
  State<YelingApp> createState() => _YelingAppState();
}

class _YelingAppState extends State<YelingApp> {
  late final GatewayClient _gateway;
  late final YelingThemeController _themeCtrl;
  List<ServerProfile> _profiles = [];
  ServerProfile? _active;

  @override
  void initState() {
    super.initState();
    _gateway = GatewayClient(store: widget.store);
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
    _gateway.dispose();
    _themeCtrl.dispose();
    super.dispose();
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
            title: '夜绫',
            debugShowCheckedModeBanner: false,
            theme: YelingTheme.lightTheme(cfg),
            darkTheme: YelingTheme.darkTheme(cfg),
            themeMode: cfg.mode.toFlutterThemeMode(),
            home: _active == null
                ? PairingScreen(onSave: _upsertProfile)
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
