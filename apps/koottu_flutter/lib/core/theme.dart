import 'package:flutter/material.dart';

class KoottuColors {
  static const green = Color(0xff176447),
      word = Color(0xff21452b),
      plum = Color(0xff5f7d3c),
      voice = Color(0xff23704d),
      blue = Color(0xff2d7c7c),
      amber = Color(0xffa47919),
      cream = Color(0xfffffbf4),
      paper = Color(0xffffffff),
      line = Color(0xffe3e8dd),
      text = Color(0xff24312a),
      muted = Color(0xff657066),
      leaf = Color(0xffedf5e6),
      lavender = Color(0xffeef6eb),
      sky = Color(0xffe5f3ef),
      honey = Color(0xfffff5d9),
      peach = Color(0xffffece1),
      error = Color(0xffb42318);
}

ThemeData theme() => ThemeData(
  useMaterial3: true,
  fontFamily: 'Noto Sans',
  fontFamilyFallback: const [
    'Noto Sans Malayalam',
    'Noto Sans Devanagari',
    'Nirmala UI',
    'Roboto',
  ],
  scaffoldBackgroundColor: KoottuColors.cream,
  colorScheme: ColorScheme.fromSeed(
    seedColor: KoottuColors.green,
    brightness: Brightness.light,
  ).copyWith(
    primary: KoottuColors.green,
    onPrimary: Colors.white,
    secondary: KoottuColors.plum,
    onSecondary: Colors.white,
    surface: KoottuColors.paper,
    onSurface: KoottuColors.text,
    outline: KoottuColors.line,
    error: KoottuColors.error,
  ),
  appBarTheme: const AppBarTheme(
    backgroundColor: KoottuColors.paper,
    foregroundColor: KoottuColors.word,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    centerTitle: false,
    toolbarHeight: 64,
    titleTextStyle: TextStyle(
      color: KoottuColors.word,
      fontFamily: 'Noto Sans',
      fontSize: 19,
      fontWeight: FontWeight.w800,
    ),
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: KoottuColors.paper,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: KoottuColors.line),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: KoottuColors.line),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: KoottuColors.green, width: 2),
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      minimumSize: const Size(48, 50),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      textStyle: const TextStyle(fontWeight: FontWeight.w700),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
      side: const BorderSide(color: KoottuColors.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      textStyle: const TextStyle(fontWeight: FontWeight.w700),
    ),
  ),
  dividerTheme: const DividerThemeData(color: KoottuColors.line, space: 24),
  snackBarTheme: SnackBarThemeData(
    behavior: SnackBarBehavior.floating,
    backgroundColor: KoottuColors.word,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  ),
  textTheme: const TextTheme(
    displaySmall: TextStyle(
      fontSize: 32,
      height: 1.1,
      fontWeight: FontWeight.w800,
      color: KoottuColors.word,
    ),
    headlineMedium: TextStyle(
      fontSize: 28,
      height: 1.15,
      fontWeight: FontWeight.w800,
      color: KoottuColors.word,
    ),
    titleLarge: TextStyle(
      fontSize: 20,
      fontWeight: FontWeight.w700,
      color: KoottuColors.text,
    ),
    titleMedium: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w700,
      color: KoottuColors.text,
    ),
    bodyLarge: TextStyle(fontSize: 16, height: 1.45, color: KoottuColors.text),
    bodyMedium: TextStyle(fontSize: 14.5, height: 1.45, color: KoottuColors.text),
    labelLarge: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
  ),
);
