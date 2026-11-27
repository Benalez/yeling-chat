import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

import '../models/chat_message.dart';
import '../models/custom_sticker.dart';
import '../models/server_profile.dart';
import '../models/theme_config.dart';

class LocalStore {
  LocalStore._(this._prefs, this._db, this._docsDir);

  static const _profilesKey = 'yeling_profiles_v1';
  static const _activeIdKey = 'yeling_active_profile_id_v1';

  final SharedPreferences _prefs;
  final Database _db;
  final Directory _docsDir;

  static Future<LocalStore> open() async {
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final prefs = await SharedPreferences.getInstance();
    final String dbRoot;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      final supportDir = await getApplicationSupportDirectory();
      await supportDir.create(recursive: true);
      dbRoot = supportDir.path;
    } else {
      dbRoot = await getDatabasesPath();
    }
    final dbPath = p.join(dbRoot, 'yeling_chat_cache.db');
    final db = await openDatabase(
      dbPath,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            profile_id TEXT NOT NULL,
            seq_id INTEGER NOT NULL,
            onebot_msg_id INTEGER NOT NULL,
            direction TEXT NOT NULL,
            sender_uin TEXT NOT NULL,
            receiver_uin TEXT NOT NULL,
            sender_name TEXT NOT NULL,
            segments_json TEXT NOT NULL,
            plain_text TEXT NOT NULL,
            reply_to_msg_id INTEGER,
            client_msg_id TEXT,
            created_at INTEGER NOT NULL,
            send_status TEXT NOT NULL DEFAULT 'sent'
          )
        ''');
        await db.execute(
          'CREATE UNIQUE INDEX idx_msg_seq ON messages (profile_id, seq_id) WHERE seq_id > 0',
        );
        await db.execute(
          'CREATE INDEX idx_msg_client ON messages (profile_id, client_msg_id)',
        );
      },
    );
    final docsDir = await getApplicationDocumentsDirectory();
    return LocalStore._(prefs, db, docsDir);
  }

  List<ServerProfile> loadProfiles() {
    final raw = _prefs.getString(_profilesKey);
    if (raw == null || raw.trim().isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.whereType<Map<String, dynamic>>().map(ServerProfile.fromJson).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveProfiles(List<ServerProfile> profiles) async {
    await _prefs.setString(
      _profilesKey,
      jsonEncode(profiles.map((e) => e.toJson()).toList()),
    );
  }

  String? loadActiveProfileId() => _prefs.getString(_activeIdKey);

  Future<void> saveActiveProfileId(String? id) async {
    if (id == null || id.isEmpty) {
      await _prefs.remove(_activeIdKey);
    } else {
      await _prefs.setString(_activeIdKey, id);
    }
  }

  Future<List<ChatMessage>> loadMessages(String profileId, {int limit = 200}) async {
    final rows = await _db.query(
      'messages',
      where: 'profile_id = ?',
      whereArgs: [profileId],
      orderBy: 'CASE WHEN seq_id > 0 THEN seq_id ELSE 999999999 END DESC, created_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(ChatMessage.fromDbRow).toList().reversed.toList();
  }

  Future<int> getMaxSeqId(String profileId) async {
    final rows = await _db.rawQuery(
      'SELECT COALESCE(MAX(seq_id), 0) AS max_seq FROM messages WHERE profile_id = ?',
      [profileId],
    );
    if (rows.isEmpty) return 0;
    return (rows.first['max_seq'] as num?)?.toInt() ?? 0;
  }

  Future<void> upsertMessages(String profileId, List<ChatMessage> items) async {
    if (items.isEmpty) return;
    await _db.transaction((txn) async {
      for (final msg in items) {
        if (msg.clientMsgId != null && msg.clientMsgId!.isNotEmpty) {
          await txn.delete(
            'messages',
            where: 'profile_id = ? AND client_msg_id = ?',
            whereArgs: [profileId, msg.clientMsgId],
          );
        }
        await txn.insert(
          'messages',
          msg.toDbRow(profileId),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> deleteProfileData(String profileId) async {
    await _db.delete('messages', where: 'profile_id = ?', whereArgs: [profileId]);
    final cacheDir = Directory(p.join(_docsDir.path, 'yeling_media', profileId));
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  }

  Future<void> clearMediaCache(String profileId) async {
    final cacheDir = Directory(p.join(_docsDir.path, 'yeling_media', profileId));
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  }

  Future<File> mediaCacheFile(String profileId, String mediaId, String ext) async {
    final dir = Directory(p.join(_docsDir.path, 'yeling_media', profileId));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final cleanExt = ext.startsWith('.') ? ext : (ext.isEmpty ? '' : '.$ext');
    return File(p.join(dir.path, '$mediaId$cleanExt'));
  }

  Future<File> avatarFile(String profileId, String role) async {
    return mediaCacheFile(profileId, 'avatar_$role', '.img');
  }

  String loadAvatarVersion(String profileId, String role) {
    return _prefs.getString('yeling_avatar_ver_${profileId}_$role') ?? '';
  }

  Future<void> saveAvatarVersion(String profileId, String role, String version) async {
    final key = 'yeling_avatar_ver_${profileId}_$role';
    if (version.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, version);
    }
  }

  YelingThemeConfig loadThemeConfig() {
    return YelingThemeConfig.decode(_prefs.getString('yeling_theme_config_v1'));
  }

  Future<void> saveThemeConfig(YelingThemeConfig config) async {
    await _prefs.setString('yeling_theme_config_v1', config.encode());
  }

  List<CustomSticker> loadCustomStickers() {
    return CustomSticker.decodeList(_prefs.getString('yeling_custom_stickers_v1'));
  }

  Future<void> saveCustomStickers(List<CustomSticker> items) async {
    await _prefs.setString('yeling_custom_stickers_v1', CustomSticker.encodeList(items));
  }

  List<String> loadStickerCategories() {
    final raw = _prefs.getString('yeling_sticker_categories_v1');
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveStickerCategories(List<String> categories) async {
    final clean = <String>[];
    for (final c in categories) {
      final t = c.trim();
      if (t.isNotEmpty && !clean.contains(t)) {
        clean.add(t);
      }
    }
    await _prefs.setString('yeling_sticker_categories_v1', jsonEncode(clean));
  }

  Future<File> customStickerFile(String id, String ext) async {
    final docs = await getApplicationDocumentsDirectory();
    final safeExt = ext.startsWith('.') ? ext : '.$ext';
    final dir = Directory(p.join(docs.path, 'yeling_custom_stickers'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, '$id$safeExt'));
  }
}
