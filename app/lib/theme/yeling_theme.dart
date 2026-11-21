import 'package:flutter/material.dart';

class YelingTheme {
  static const Color crimson = Color(0xFFE11D48);
  static const Color softCrimson = Color(0xFFFB7185);
  static const Color obsidian = Color(0xFF0E1017);
  static const Color cardDark = Color(0xFF171A24);
  static const Color botBubbleDark = Color(0xFF202534);
  static const Color userBubbleDark = Color(0xFF9F1239);
  static const Color borderDark = Color(0xFF2B3144);

  static ThemeData darkTheme() {
    const scheme = ColorScheme.dark(
      primary: crimson,
      secondary: softCrimson,
      surface: cardDark,
      onSurface: Color(0xFFF3F4F8),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: obsidian,
      appBarTheme: const AppBarTheme(
        backgroundColor: cardDark,
        foregroundColor: Color(0xFFF3F4F8),
        elevation: 0,
      ),
    );
  }

  static ThemeData lightTheme() {
    const scheme = ColorScheme.light(
      primary: crimson,
      secondary: softCrimson,
      surface: Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFFF6F7FB),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        foregroundColor: Color(0xFF181A22),
        elevation: 0,
      ),
    );
  }
}
