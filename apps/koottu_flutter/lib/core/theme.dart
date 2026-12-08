import 'package:flutter/material.dart';

class KoottuColors {
  static const green = Color(0xff176447),
      word = Color(0xff21452b),
      plum = Color(0xff87346f),
      voice = Color(0xff72268b),
      blue = Color(0xff205c86),
      amber = Color(0xff975b09),
      cream = Color(0xfffcf8f1),
      line = Color(0xffe4ddd4),
      text = Color(0xff20241f),
      muted = Color(0xff625c59),
      leaf = Color(0xffe8f3e5),
      lavender = Color(0xfff3e6f7),
      sky = Color(0xffddeef5),
      honey = Color(0xfffff0d6),
      peach = Color(0xfffbe9d8),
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
    primary: KoottuColors.green,
    secondary: KoottuColors.plum,
    surface: Colors.white,
    error: KoottuColors.error,
  ),
  appBarTheme: const AppBarTheme(
    backgroundColor: KoottuColors.green,
    foregroundColor: Colors.white,
    centerTitle: false,
    toolbarHeight: 66,
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: Colors.white,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      minimumSize: const Size(48, 50),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
  ),
  textTheme: const TextTheme(
    headlineMedium: TextStyle(
      fontSize: 28,
      fontWeight: FontWeight.w800,
      color: KoottuColors.word,
    ),
    titleLarge: TextStyle(
      fontSize: 21,
      fontWeight: FontWeight.w700,
      color: KoottuColors.text,
    ),
    titleMedium: TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w700,
      color: KoottuColors.text,
    ),
    bodyMedium: TextStyle(fontSize: 15, height: 1.4, color: KoottuColors.text),
  ),
);
