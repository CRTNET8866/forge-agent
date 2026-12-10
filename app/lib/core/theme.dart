// 主题：Material 3 + 等宽强调的编辑器气质
import 'package:flutter/material.dart';

const kMono = 'monospace';

ThemeData buildTheme({required bool dark, required Color seed, double fontScale = 1.0}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: seed,
    brightness: dark ? Brightness.dark : Brightness.light,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: dark ? const Color(0xFF0E1014) : const Color(0xFFF7F8FA),
    fontFamilyFallback: const ['Noto Sans CJK SC', 'Source Han Sans'],
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(fontSizeFactor: fontScale),
    appBarTheme: AppBarTheme(
      backgroundColor: dark ? const Color(0xFF12151B) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: dark ? Colors.white : const Color(0xFF111318),
        fontSize: 18 * fontScale,
        fontWeight: FontWeight.w600,
      ),
    ),
    cardTheme: CardTheme(
      color: dark ? const Color(0xFF161A21) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: dark ? const Color(0xFF232833) : const Color(0xFFE6E8EE)),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: dark ? const Color(0xFF232833) : const Color(0xFFE6E8EE),
      thickness: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF151A22) : Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: dark ? const Color(0xFF2A3140) : const Color(0xFFDDE1E8)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: dark ? const Color(0xFF2A3140) : const Color(0xFFDDE1E8)),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      isDense: true,
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: dark ? const Color(0xFF2A3140) : const Color(0xFFDDE1E8)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF232833) : const Color(0xFF2A2F3A),
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: dark ? const Color(0xFF12151B) : Colors.white,
      selectedItemColor: scheme.primary,
      unselectedItemColor: dark ? const Color(0xFF7C8698) : const Color(0xFF8A909E),
      type: BottomNavigationBarType.fixed,
      showUnselectedLabels: true,
      elevation: 0,
    ),
  );
}

Color roleColor(MsgRoleLike role, ColorScheme scheme) {
  switch (role) {
    case MsgRoleLike.user:
      return scheme.primary;
    case MsgRoleLike.tool:
      return scheme.tertiary;
    case MsgRoleLike.error:
      return scheme.error;
    case MsgRoleLike.assistant:
      return scheme.secondary;
  }
}

enum MsgRoleLike { user, assistant, tool, error }
