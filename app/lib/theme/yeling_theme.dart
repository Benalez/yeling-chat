import 'package:flutter/material.dart';

import '../models/theme_config.dart';
import '../services/local_store.dart';

@immutable
class YelingPaletteExtension extends ThemeExtension<YelingPaletteExtension> {
  const YelingPaletteExtension({
    required this.accent,
    required this.secondary,
    required this.chatBackground,
    required this.cardSurface,
    required this.userBubble,
    required this.onUserBubble,
    required this.botBubble,
    required this.onBotBubble,
    required this.border,
  });

  final Color accent;
  final Color secondary;
  final Color chatBackground;
  final Color cardSurface;
  final Color userBubble;
  final Color onUserBubble;
  final Color botBubble;
  final Color onBotBubble;
  final Color border;

  static YelingPaletteExtension of(BuildContext context) {
    final ext = Theme.of(context).extension<YelingPaletteExtension>();
    if (ext != null) return ext;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return YelingPaletteExtension(
      accent: YelingTheme.crimson,
      secondary: YelingTheme.softCrimson,
      chatBackground: dark ? YelingTheme.obsidian : const Color(0xFFF6F7FB),
      cardSurface: dark ? YelingTheme.cardDark : Colors.white,
      userBubble: dark ? YelingTheme.userBubbleDark : YelingTheme.crimson,
      onUserBubble: Colors.white,
      botBubble: dark ? YelingTheme.botBubbleDark : Colors.white,
      onBotBubble: dark ? const Color(0xFFF3F4F8) : const Color(0xFF181A22),
      border: dark ? YelingTheme.borderDark : const Color(0xFFE4E7F0),
    );
  }

  @override
  YelingPaletteExtension copyWith({
    Color? accent,
    Color? secondary,
    Color? chatBackground,
    Color? cardSurface,
    Color? userBubble,
    Color? onUserBubble,
    Color? botBubble,
    Color? onBotBubble,
    Color? border,
  }) {
    return YelingPaletteExtension(
      accent: accent ?? this.accent,
      secondary: secondary ?? this.secondary,
      chatBackground: chatBackground ?? this.chatBackground,
      cardSurface: cardSurface ?? this.cardSurface,
      userBubble: userBubble ?? this.userBubble,
      onUserBubble: onUserBubble ?? this.onUserBubble,
      botBubble: botBubble ?? this.botBubble,
      onBotBubble: onBotBubble ?? this.onBotBubble,
      border: border ?? this.border,
    );
  }

  @override
  YelingPaletteExtension lerp(ThemeExtension<YelingPaletteExtension>? other, double t) {
    if (other is! YelingPaletteExtension) return this;
    return YelingPaletteExtension(
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      secondary: Color.lerp(secondary, other.secondary, t) ?? secondary,
      chatBackground: Color.lerp(chatBackground, other.chatBackground, t) ?? chatBackground,
      cardSurface: Color.lerp(cardSurface, other.cardSurface, t) ?? cardSurface,
      userBubble: Color.lerp(userBubble, other.userBubble, t) ?? userBubble,
      onUserBubble: Color.lerp(onUserBubble, other.onUserBubble, t) ?? onUserBubble,
      botBubble: Color.lerp(botBubble, other.botBubble, t) ?? botBubble,
      onBotBubble: Color.lerp(onBotBubble, other.onBotBubble, t) ?? onBotBubble,
      border: Color.lerp(border, other.border, t) ?? border,
    );
  }
}

class _SymmetricSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const _SymmetricSlidePageTransitionsBuilder();

  static final Animatable<Offset> _enterTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeInOutCubic));

  static final Animatable<Offset> _exitTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.25, 0.0),
  ).chain(CurveTween(curve: Curves.easeInOutCubic));

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return SlideTransition(
      position: secondaryAnimation.drive(_exitTween),
      child: SlideTransition(
        position: animation.drive(_enterTween),
        child: child,
      ),
    );
  }
}

class YelingTheme {
  static const PageTransitionsTheme _symmetricTransitions = PageTransitionsTheme(
    builders: {
      TargetPlatform.android: _SymmetricSlidePageTransitionsBuilder(),
      TargetPlatform.iOS: _SymmetricSlidePageTransitionsBuilder(),
      TargetPlatform.macOS: _SymmetricSlidePageTransitionsBuilder(),
      TargetPlatform.windows: _SymmetricSlidePageTransitionsBuilder(),
      TargetPlatform.linux: _SymmetricSlidePageTransitionsBuilder(),
      TargetPlatform.fuchsia: _SymmetricSlidePageTransitionsBuilder(),
    },
  );
  static const Color crimson = Color(0xFFE11D48);
  static const Color softCrimson = Color(0xFFFB7185);
  static const Color obsidian = Color(0xFF0E1017);
  static const Color cardDark = Color(0xFF171A24);
  static const Color botBubbleDark = Color(0xFF202534);
  static const Color userBubbleDark = Color(0xFF9F1239);
  static const Color borderDark = Color(0xFF2B3144);

  static ThemeData darkTheme([YelingThemeConfig config = const YelingThemeConfig()]) {
    final accent = config.resolveAccentColor();
    final secondary = config.resolveSecondaryColor();
    final chatBg = config.resolveChatBackgroundColor(Brightness.dark);
    final userBubble = config.resolveUserBubbleColor(Brightness.dark);
    final botBubble = config.resolveBotBubbleColor(Brightness.dark);
    final scheme = ColorScheme.dark(
      primary: accent,
      secondary: secondary,
      surface: cardDark,
      onSurface: const Color(0xFFF3F4F8),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: chatBg,
      pageTransitionsTheme: _symmetricTransitions,
      appBarTheme: const AppBarTheme(
        backgroundColor: cardDark,
        foregroundColor: Color(0xFFF3F4F8),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: cardDark,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: borderDark, width: 0.6),
        ),
      ),
      extensions: [
        YelingPaletteExtension(
          accent: accent,
          secondary: secondary,
          chatBackground: chatBg,
          cardSurface: cardDark,
          userBubble: userBubble,
          onUserBubble: YelingThemeConfig.readableForegroundFor(userBubble),
          botBubble: botBubble,
          onBotBubble: YelingThemeConfig.readableForegroundFor(botBubble),
          border: borderDark,
        ),
      ],
    );
  }

  static ThemeData lightTheme([YelingThemeConfig config = const YelingThemeConfig()]) {
    final accent = config.resolveAccentColor();
    final secondary = config.resolveSecondaryColor();
    final chatBg = config.resolveChatBackgroundColor(Brightness.light);
    final userBubble = config.resolveUserBubbleColor(Brightness.light);
    final botBubble = config.resolveBotBubbleColor(Brightness.light);
    final scheme = ColorScheme.light(
      primary: accent,
      secondary: secondary,
      surface: Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: chatBg,
      pageTransitionsTheme: _symmetricTransitions,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        foregroundColor: Color(0xFF181A22),
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFE4E7F0), width: 0.6),
        ),
      ),
      extensions: [
        YelingPaletteExtension(
          accent: accent,
          secondary: secondary,
          chatBackground: chatBg,
          cardSurface: Colors.white,
          userBubble: userBubble,
          onUserBubble: YelingThemeConfig.readableForegroundFor(userBubble),
          botBubble: botBubble,
          onBotBubble: YelingThemeConfig.readableForegroundFor(botBubble),
          border: const Color(0xFFE4E7F0),
        ),
      ],
    );
  }
}

class YelingThemeController extends ValueNotifier<YelingThemeConfig> {
  YelingThemeController(this.store, [YelingThemeConfig? initial])
      : super(initial ?? store.loadThemeConfig());

  final LocalStore store;

  Future<void> updateTheme(YelingThemeConfig next) async {
    value = next;
    await store.saveThemeConfig(next);
  }
}

class YelingThemeScope extends InheritedNotifier<YelingThemeController> {
  const YelingThemeScope({
    super.key,
    required YelingThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static YelingThemeController? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<YelingThemeScope>()?.notifier;
  }

  static YelingThemeController of(BuildContext context) {
    final ctrl = maybeOf(context);
    assert(ctrl != null, 'YelingThemeScope not found in context');
    return ctrl!;
  }
}

