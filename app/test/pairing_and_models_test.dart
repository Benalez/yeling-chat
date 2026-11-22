import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:yeling_chat/models/chat_message.dart';
import 'package:yeling_chat/models/server_profile.dart';
import 'package:yeling_chat/screens/chat_screen.dart';
import 'package:yeling_chat/services/face_catalog.dart';
import 'package:yeling_chat/widgets/yeling_avatar.dart';

void main() {
  test('ServerProfile pairing URI round-trip works for friends', () {
    const profile = ServerProfile(
      id: 'p1',
      name: '夜绫远程',
      httpBaseUrl: 'https://hk.natfrp.cloud:23456',
      wsUrl: 'wss://hk.natfrp.cloud:23456/ws',
      accessToken: 'tok_abc_123',
      tlsSha256: '93308e6bf1f1906055193ff3692b6f6149a921a960e6d8a4b5f6a37117e767a3',
      botName: '夜绫',
      botUin: '100000001',
      userUin: '200000001',
    );
    final uri = profile.toPairingUri();
    expect(uri.startsWith('yeling://pair?d='), isTrue);

    final parsed = ServerProfile.tryParsePairing(uri);
    expect(parsed, isNotNull);
    expect(parsed!.httpBaseUrl, 'https://hk.natfrp.cloud:23456');
    expect(parsed.wsUrl, 'wss://hk.natfrp.cloud:23456/ws');
    expect(parsed.accessToken, 'tok_abc_123');
    expect(parsed.normalizedPin, '93308E6BF1F1906055193FF3692B6F6149A921A960E6D8A4B5F6A37117E767A3');
  });

  test('ChatMessage decodes text, record, and reply segments', () {
    final msg = ChatMessage.fromGatewayJson({
      'seq_id': 12,
      'onebot_msg_id': 100012,
      'direction': 'bot',
      'sender_uin': '100000001',
      'receiver_uin': '200000001',
      'sender_name': '夜绫',
      'reply_to_msg_id': 100006,
      'plain_text': '八点二十，马克思主义基本原理',
      'created_at': 1795232038,
      'segments': [
        {'type': 'reply', 'id': 100006},
        {'type': 'text', 'text': '八点二十，马克思主义基本原理'},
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
          body: YelingAvatar(fallbackText: '夜绫', radius: 20),
        ),
      ),
    );
    expect(find.text('夜'), findsOneWidget);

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
          body: YelingAvatar(fallbackText: '夜绫', avatarBytes: tinyPng, radius: 20),
        ),
      ),
    );
    expect(find.text('夜'), findsNothing);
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
}
