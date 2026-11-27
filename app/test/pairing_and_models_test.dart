import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:yeling_chat/models/chat_message.dart';
import 'package:yeling_chat/models/custom_sticker.dart';
import 'package:yeling_chat/models/push_settings.dart';
import 'package:yeling_chat/models/quick_action.dart';
import 'package:yeling_chat/models/server_profile.dart';
import 'package:yeling_chat/screens/chat_screen.dart';
import 'package:yeling_chat/services/face_catalog.dart';
import 'package:yeling_chat/services/miband_health_parser.dart';
import 'package:yeling_chat/services/sticker_intent.dart';
import 'package:yeling_chat/services/xiaomi_health_service.dart';
import 'package:yeling_chat/widgets/message_bubble.dart';
import 'package:yeling_chat/widgets/yeling_avatar.dart';

void main() {
  test('ServerProfile pairing URI supports astrchat:// and legacy yeling://', () {
    const profile = ServerProfile(
      id: 'p1',
      name: '云端伙伴',
      httpBaseUrl: 'https://chat.example.com',
      wsUrl: 'wss://chat.example.com/ws',
      accessToken: 'tok_abc_123',
      tlsSha256: '',
      roomId: 'alice',
      botName: '星伴',
      userName: '小明',
      botUin: '100000001',
      userUin: '200000001',
    );
    final uri = profile.toPairingUri();
    expect(uri.startsWith('astrchat://pair?d='), isTrue);

    final parsed = ServerProfile.tryParsePairing(uri);
    expect(parsed, isNotNull);
    expect(parsed!.httpBaseUrl, 'https://chat.example.com');
    expect(parsed.wsUrl, 'wss://chat.example.com/ws');
    expect(parsed.accessToken, 'tok_abc_123');
    expect(parsed.roomId, 'alice');
    expect(parsed.botName, '星伴');
    expect(parsed.userName, '小明');
    expect(parsed.normalizedPin, '');

    final legacyUri = profile.toPairingUri(legacyScheme: true);
    expect(legacyUri.startsWith('yeling://pair?d='), isTrue);
    final parsedLegacy = ServerProfile.tryParsePairing(legacyUri);
    expect(parsedLegacy, isNotNull);
    expect(parsedLegacy!.httpBaseUrl, 'https://chat.example.com');
    expect(parsedLegacy.accessToken, 'tok_abc_123');
    expect(parsedLegacy.isDemo, isFalse);
  });

  test('ServerProfile.demo creates offline preview profile and round-trips JSON', () {
    final demo = ServerProfile.demo();
    expect(demo.isDemo, isTrue);
    expect(demo.id, 'demo_local_preview');
    expect(demo.httpBaseUrl, 'demo://local');

    final restored = ServerProfile.fromJson(demo.toJson());
    expect(restored.isDemo, isTrue);
    expect(restored.botName, demo.botName);
    expect(restored.userName, demo.userName);
  });

  test('QuickAction and PushSettings serialize cleanly', () {
    final actions = QuickAction.parseList([
      {'id': 'a1', 'label': '查天气', 'command': '/weather', 'icon': 'wb_sunny'},
      {'id': 'bad', 'label': '', 'command': '/x'},
    ]);
    expect(actions.length, 1);
    expect(actions.first.label, '查天气');
    expect(actions.first.iconData, Icons.wb_sunny_outlined);

    final push = PushSettings.fromJson({
      'bark_url': 'https://api.day.app/TestKey',
      'bark_sound': 'calypso',
      'notify_preview': false,
    });
    expect(push.isConfigured, isTrue);
    expect(push.barkSound, 'calypso');
    expect(push.notifyPreview, isFalse);
  });

  test('Message grouping and time divider helpers behave cleanly', () {
    const m1 = ChatMessage(
      seqId: 1,
      onebotMsgId: 1001,
      direction: 'bot',
      senderUin: '1',
      receiverUin: '2',
      senderName: '星伴',
      segments: [MessageSegment(type: 'text', text: '第一句')],
      plainText: '第一句',
      createdAt: 1700000000,
    );
    const m2 = ChatMessage(
      seqId: 2,
      onebotMsgId: 1002,
      direction: 'bot',
      senderUin: '1',
      receiverUin: '2',
      senderName: '星伴',
      segments: [MessageSegment(type: 'text', text: '第二句')],
      plainText: '第二句',
      createdAt: 1700000020,
    );
    const m3 = ChatMessage(
      seqId: 3,
      onebotMsgId: 1003,
      direction: 'bot',
      senderUin: '1',
      receiverUin: '2',
      senderName: '星伴',
      segments: [MessageSegment(type: 'text', text: '半小时后')],
      plainText: '半小时后',
      createdAt: 1700001800,
    );
    expect(shouldShowTimeDivider(null, m1), isTrue);
    expect(shouldShowTimeDivider(m1, m2), isFalse);
    expect(isCompactBurstContinuation(m1, m2), isTrue);
    expect(shouldShowTimeDivider(m2, m3), isTrue);
    expect(isCompactBurstContinuation(m2, m3), isFalse);
    expect(formatMessageTimeDivider(m1.createdAt), isNotEmpty);
  });

  test('ChatMessage decodes text, record, and reply segments', () {
    final msg = ChatMessage.fromGatewayJson({
      'seq_id': 12,
      'onebot_msg_id': 100012,
      'direction': 'bot',
      'sender_uin': '100000001',
      'receiver_uin': '200000001',
      'sender_name': '星伴',
      'reply_to_msg_id': 100006,
      'plain_text': '你好呀',
      'created_at': 1795232038,
      'segments': [
        {'type': 'reply', 'id': 100006},
        {'type': 'text', 'text': '你好呀'},
        {'type': 'record', 'media_id': 'abc', 'url': '/api/v1/media/abc', 'size_bytes': 12000},
      ],
    });
    expect(msg.seqId, 12);
    expect(msg.replyToMsgId, 100006);
    expect(msg.segments.length, 3);
    expect(msg.segments[2].type, 'record');
  });

  test('FaceCatalog maps QQ face IDs', () {
    expect(FaceCatalog.formatBadge('179', ''), contains('doge'));
    expect(FaceCatalog.formatBadge('999', '自定义'), '[自定义]');
  });

  testWidgets('YelingAvatar renders fallback initial or custom image', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: YelingAvatar(fallbackText: '星伴', radius: 20),
        ),
      ),
    );
    expect(find.text('星'), findsOneWidget);

    final tinyPng = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
      0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: YelingAvatar(fallbackText: '星伴', avatarBytes: tinyPng, radius: 20),
        ),
      ),
    );
    expect(find.text('星'), findsNothing);
    final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
    expect(avatar.backgroundImage, isA<MemoryImage>());
  });

  test('Desktop Enter helper respects Shift+Enter and IME composition', () {
    const downEnter = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.enter,
      logicalKey: LogicalKeyboardKey.enter,
      timeStamp: Duration.zero,
    );
    const plainValue = TextEditingValue(text: '你好');
    const composingValue = TextEditingValue(
      text: 'nihao',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 0, end: 5),
    );

    expect(
      shouldSubmitDesktopEnter(downEnter, plainValue, isShiftPressed: false),
      isTrue,
    );
    expect(
      shouldSubmitDesktopEnter(downEnter, plainValue, isShiftPressed: true),
      isFalse,
    );
    expect(
      shouldSubmitDesktopEnter(downEnter, composingValue, isShiftPressed: false),
      isFalse,
    );
  });

  test('Sticker intent extractor, GIF sniffer, and PushSettings webhook work cleanly', () {
    expect(extractMeaningfulStickerName(label: '委屈哭哭'), '委屈哭哭');
    expect(extractMeaningfulStickerName(filename: '抱抱.gif'), '抱抱');
    expect(extractMeaningfulStickerName(filename: 'IMG_20261125_012345.jpg'), '');
    expect(extractMeaningfulStickerName(filename: 'image_picker_123456.gif'), '');
    expect(extractMeaningfulStickerName(filename: '9f8e7d6c5b4a3210.png'), '');

    final gifMagic = Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00]);
    final sniffed = sniffImageFormat(gifMagic);
    expect(sniffed, isNotNull);
    expect(sniffed!.ext, '.gif');
    expect(sniffed.mime, 'image/gif');

    const sticker = CustomSticker(
      id: 's1',
      label: '摸摸头',
      filename: 'abc.gif',
      mimeType: 'image/gif',
    );
    expect(sticker.isGif, isTrue);
    expect(sticker.semanticName, '摸摸头');

    const msg = ChatMessage(
      seqId: 9,
      onebotMsgId: 100009,
      direction: 'user',
      senderUin: '2',
      receiverUin: '1',
      senderName: '我',
      segments: [
        MessageSegment(
          type: 'image',
          mediaId: 'm1',
          filename: 'm1.gif',
          mimeType: 'image/gif',
          isSticker: true,
          stickerName: '摸摸头',
        ),
      ],
      plainText: '',
      createdAt: 1700000000,
    );
    expect(msg.quotePreview, '[表情: 摸摸头]');

    final whPush = PushSettings.fromJson({
      'webhook_url': 'https://push.example.com/hook',
    });
    expect(whPush.isConfigured, isTrue);
    expect(whPush.toJson()['webhook_url'], 'https://push.example.com/hook');

    expect(
      PushSettings.normalizeBarkUrl('https://api.day.app/MyKey123/这里改成你自己的推送内容/'),
      'https://api.day.app/MyKey123',
    );
    expect(
      PushSettings.normalizeBarkUrl('https://api.day.app/MyKey123/'),
      'https://api.day.app/MyKey123',
    );
    expect(
      PushSettings.normalizeBarkUrl('https://bark.myhost.com/custom/MyKey123/'),
      'https://bark.myhost.com/custom/MyKey123',
    );

    expect(FaceCatalog.items.length, greaterThanOrEqualTo(45));
    FaceCatalog.recordRecent('179');
    expect(FaceCatalog.recentFaces.first.id, '179');
  });

  test('MiBandHealthParser parses Mi Fitness CSV and Zepp Life CSV cleanly', () {
    const miFitnessCsv = 'Uid,Sid,Key,Time,Value,UpdateTime\n'
        '100,band,steps,1795600000,"{""steps"":9210,""calories"":410,""distance"":6200}",1795600000\n'
        '100,band,resting_heart_rate,1795600100,"{""bpm"":61}",1795600100\n'
        '100,band,heart_rate,1795600200,"{""bpm"":78,""avg_hr"":73,""max_hr"":112,""min_hr"":52}",1795600200\n'
        '100,band,sleep,1795600300,"{""duration"":420,""sleep_deep_duration"":96,""sleep_light_duration"":240,""sleep_rem_duration"":84}",1795600300\n'
        '100,band,spo2,1795600400,"{""spo2"":98}",1795600400\n'
        '100,band,stress,1795600500,"{""stress"":35}",1795600500\n';

    final miParsed = MiBandHealthParser.parseBytes(
      Uint8List.fromList(utf8.encode(miFitnessCsv)),
      filename: 'hlth_center_aggregated_fitness_data.csv',
    );
    expect(miParsed, isNotNull);
    expect(miParsed!.payload['steps'], 9210);
    expect(miParsed.payload['resting_bpm'], 61);
    expect(miParsed.payload['latest_bpm'], 78);
    expect(miParsed.payload['blood_oxygen'], 98);
    expect(miParsed.payload['stress'], 35);
    expect(miParsed.payload['sleep_hours'], 420);

    const zeppSleepCsv = 'date,deepSleepTime,shallowSleepTime,wakeTime,REMTime\n'
        '2026-11-24,80,220,10,60\n'
        '2026-11-25,105,240,5,75\n';
    final zeppParsed = MiBandHealthParser.parseBytes(
      Uint8List.fromList(utf8.encode(zeppSleepCsv)),
      filename: 'SLEEP.csv',
    );
    expect(zeppParsed, isNotNull);
    expect(zeppParsed!.payload['sleep_minutes'], 420);
    expect(zeppParsed.payload['recorded_at'], '2026-11-25');
  });

  test('isAnimatedImageBytes distinguishes multi-frame GIF/WebP/APNG from static 1-frame images', () {
    // 1-frame static GIF87a (no GCT, 1 image descriptor 0x2C, 1x1 LZW block, trailer 0x3B)
    final staticGif87a = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x37, 0x61, // GIF87a
      0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, // LSD (no GCT)
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // Frame 1 descriptor
      0x02, 0x02, 0x44, 0x01, 0x00, // LZW min code size + 2-byte sub-block + terminator
      0x3B, // Trailer
    ]);
    expect(isAnimatedImageBytes(staticGif87a), isFalse);

    // 2-frame animated GIF89a with Graphics Control Extension
    final animatedGif89a = Uint8List.fromList([
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // GIF89a
      0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, // LSD (no GCT)
      0x21, 0xF9, 0x04, 0x00, 0x0A, 0x00, 0x00, 0x00, // GCE
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // Frame 1
      0x02, 0x02, 0x44, 0x01, 0x00,
      0x21, 0xF9, 0x04, 0x00, 0x0A, 0x00, 0x00, 0x00, // GCE
      0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // Frame 2
      0x02, 0x02, 0x44, 0x01, 0x00,
      0x3B,
    ]);
    expect(isAnimatedImageBytes(animatedGif89a), isTrue);

    // Animated WebP (VP8X with animation bit 0x02) vs static WebP (VP8X with 0x00)
    final animWebp = Uint8List.fromList([
      0x52, 0x49, 0x46, 0x46, 0x20, 0x00, 0x00, 0x00,
      0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x58,
      0x0A, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
    ]);
    final staticWebp = Uint8List.fromList([
      0x52, 0x49, 0x46, 0x46, 0x20, 0x00, 0x00, 0x00,
      0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x58,
      0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ]);
    expect(isAnimatedImageBytes(animWebp), isTrue);
    expect(isAnimatedImageBytes(staticWebp), isFalse);

    // Static PNG vs APNG (acTL with 3 frames before IDAT)
    final staticPng = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
      0x00, 0x00, 0x00, 0x00, 0x49, 0x44, 0x41, 0x54, 0x00, 0x00, 0x00, 0x00,
    ]);
    final apng = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x08, 0x61, 0x63, 0x54, 0x4C, // acTL len=8
      0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, // num_frames=3, num_plays=0
      0x00, 0x00, 0x00, 0x00, // CRC
    ]);
    expect(isAnimatedImageBytes(staticPng), isFalse);
    expect(isAnimatedImageBytes(apng), isTrue);
  });

  test('XiaomiMiCrypto matches mi-fitness 0.2.0 RC4/SHA1 signing and decryption', () {
    const ssec = 'MDEyMzQ1Njc4OWFiY2RlZg==';
    const nonce = 'QUJDREVGR0gByv4A';
    expect(
      XiaomiMiCrypto.computeSignedNonce(ssec, nonce),
      '6JjwF3FrBTPibYmLgqAJeNy59fbByU7+O8Qxv5IbBnc=',
    );

    final encrypted = XiaomiMiCrypto.buildEncryptedParamsWithNonce(
      method: 'GET',
      urlPath: '/app/v1/data/get_aggregated_fitness_data_by_time',
      ssecurity: ssec,
      nonce: nonce,
      params: const {
        'key': 'steps',
        'tag': 'daily_report',
        'start_time': 1700000000,
        'end_time': 1700086400,
        'limit': 15,
      },
    );
    expect(
      encrypted['data'],
      'MJlPz7YOeT7KpmQIAb+mYhWIwoo1M8srLkn9wXwb+3lBw+IjiSguciS9ePbW3JFHyuM+sjVQ1+OXuGjqeOm/Tknb1rJRj0WND7E290ElB0lKiln5ZDJbGWycQ7Jn',
    );
    expect(
      encrypted['rc4_hash__'],
      '438w94d832xR2B4tzDHmxhntcLAIvSsCyg4mrQ==',
    );
    expect(
      encrypted['signature'],
      'QFWbeNwRwAbj/rxI4TqCXy22SGU=',
    );
    expect(encrypted['_nonce'], nonce);

    final decrypted = XiaomiMiCrypto.decryptResponse(
      ssec,
      nonce,
      'MJlHxatJYSaJ/iMKF+7/LBXLn9Mtdc4+Jnro930KqSxo6r1y',
    );
    expect(decrypted, {
      'code': 0,
      'result': {'data_list': <dynamic>[]},
    });
  });

  test('XiaomiDayRecord converts daily metrics to gateway health payload', () {
    const record = XiaomiDayRecord(
      day: '2026-11-27',
      isToday: true,
      steps: 8640,
      distanceM: 6150,
      activityCalories: 310,
      sleepMinutes: 450,
      deepMinutes: 105,
      remMinutes: 90,
      avgHr: 74,
      restingHr: 59,
      intensityMinutes: 42,
      standCount: 11,
      spo2Avg: 98,
    );
    final payload = record.toGatewayHealthPayload();
    expect(payload['source'], 'xiaomi_health_cloud');
    expect(payload['recorded_at'], '2026-11-27');
    expect(payload['steps'], 8640);
    expect(payload['distance_km'], 6.15);
    expect(payload['sleep_hours'], 7.5);
    expect(payload['sleep_deep_hours'], 1.75);
    expect(payload['sleep_rem_hours'], 1.5);
    expect(payload['latest_bpm'], 74);
    expect(payload['resting_bpm'], 59);
    expect(payload['blood_oxygen'], 98);
    expect(payload['active_energy_kcal'], 310);
    expect(payload['exercise_minutes'], 42);
    expect(payload['stand_count'], 11);
  });

  test('CustomSticker category serialization and candidate matching work as expected', () {
    const stickers = [
      CustomSticker(id: 's1', mediaId: 'm1', label: '抱抱', category: '贴贴'),
      CustomSticker(id: 's2', mediaId: 'm2', label: '抱抱大哭', category: '情绪'),
      CustomSticker(id: 's3', mediaId: 'm3', label: '晚安', category: '日常'),
      CustomSticker(id: 's4', mediaId: 'm4', filename: '摸头.gif'),
    ];

    expect(stickers.first.displayCategory, '贴贴');
    expect(stickers.last.displayCategory, '默认');

    final encoded = CustomSticker.encodeList(stickers);
    final decoded = CustomSticker.decodeList(encoded);
    expect(decoded.first.category, '贴贴');
    expect(decoded.last.category, '');

    final candidates = matchCandidateStickers(stickers, '抱抱');
    expect(candidates.map((s) => s.id).toList(), ['s1', 's2']);

    final catCandidates = matchCandidateStickers(stickers, '日常');
    expect(catCandidates.map((s) => s.id).toList(), ['s3']);

    expect(matchCandidateStickers(stickers, ''), isEmpty);
    expect(matchCandidateStickers(stickers, '这是一段很长的普通聊天句子不会触发候选'), isEmpty);

    expect(FaceCatalog.categories, ['全部', '表情', '互动', '趣味']);
    expect(FaceCatalog.byCategory('互动').any((f) => f.name == '拥抱'), isTrue);
  });
}
