import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yeling_chat/models/custom_sticker.dart';
import 'package:yeling_chat/models/theme_config.dart';
import 'package:yeling_chat/screens/chat_screen.dart';
import 'package:yeling_chat/theme/yeling_theme.dart';
import 'package:yeling_chat/widgets/theme_customization_card.dart';

void main() {
  test('YelingThemeConfig serializes presets and custom colors cleanly', () {
    final base = YelingThemeConfig.fromPreset(
      YelingThemeConfig.presets[1],
      mode: AppThemeModeOption.dark,
    ).copyWith(
      presetId: 'custom',
      userBubbleColorHex: 0xFF123456,
      botBubbleColorHex: 0xFF654321,
      chatBackgroundColorHex: 0xFF111218,
    );

    final decoded = YelingThemeConfig.decode(base.encode());
    expect(decoded.mode, AppThemeModeOption.dark);
    expect(decoded.presetId, 'custom');
    expect(decoded.accentColorHex, YelingThemeConfig.presets[1].accentHex);
    expect(decoded.userBubbleColorHex, 0xFF123456);
    expect(decoded.botBubbleColorHex, 0xFF654321);
    expect(decoded.chatBackgroundColorHex, 0xFF111218);

    expect(YelingThemeConfig.formatHexRgb(0xFF0EA5E9), '#0EA5E9');
    expect(YelingThemeConfig.parseHexRgb('#0ea5e9'), 0xFF0EA5E9);
    expect(YelingThemeConfig.parseHexRgb('bad'), isNull);

    expect(
      YelingThemeConfig.readableForegroundFor(Colors.white),
      const Color(0xFF181A22),
    );
    expect(
      YelingThemeConfig.readableForegroundFor(Colors.black),
      const Color(0xFFF5F6FA),
    );

    final theme = YelingTheme.darkTheme(decoded);
    final ext = theme.extension<YelingPaletteExtension>();
    expect(ext, isNotNull);
    expect(ext!.userBubble, const Color(0xFF123456));
    expect(ext.botBubble, const Color(0xFF654321));
    expect(ext.chatBackground, const Color(0xFF111218));
  });

  test('CustomSticker list encoding and displayLabel fallback work', () {
    const items = [
      CustomSticker(
        id: 'm1',
        mediaId: 'm1',
        label: '抱抱',
        filename: 'hug.gif',
        mimeType: 'image/gif',
        url: '/api/v1/media/m1',
        createdAt: 1700000000,
      ),
      CustomSticker(
        id: 'm2',
        filename: 'smile.webp',
      ),
      CustomSticker(id: 'm3'),
    ];

    final decoded = CustomSticker.decodeList(CustomSticker.encodeList(items));
    expect(decoded.length, 3);
    expect(decoded[0].displayLabel, '抱抱');
    expect(decoded[1].displayLabel, 'smile.webp');
    expect(decoded[2].displayLabel, '表情包');
  });

  testWidgets('ThemeCustomizationCard updates mode, preset, and resets', (tester) async {
    var current = const YelingThemeConfig();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (context, setState) {
                return ThemeCustomizationCard(
                  config: current,
                  onChanged: (next) => setState(() => current = next),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('深色模式'));
    await tester.pumpAndSettle();
    expect(current.mode, AppThemeModeOption.dark);

    await tester.tap(find.text('樱花微甜'));
    await tester.pumpAndSettle();
    expect(current.presetId, 'sakura_pink');
    expect(current.accentColorHex, 0xFFEC4899);

    await tester.ensureVisible(find.text('一键恢复默认配色'));
    await tester.tap(find.text('一键恢复默认配色'));
    await tester.pumpAndSettle();
    expect(current.presetId, 'crimson_rose');
    expect(current.mode, AppThemeModeOption.system);
  });

  test('shouldReportBackgroundLifecycle separates mobile and desktop cleanly', () {
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.resumed, isDesktop: false),
      isFalse,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.inactive, isDesktop: false),
      isTrue,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.hidden, isDesktop: false),
      isTrue,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.paused, isDesktop: false),
      isTrue,
    );

    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.resumed, isDesktop: true),
      isFalse,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.inactive, isDesktop: true),
      isFalse,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.hidden, isDesktop: true),
      isTrue,
    );
    expect(
      shouldReportBackgroundLifecycle(AppLifecycleState.paused, isDesktop: true),
      isTrue,
    );
  });
}
