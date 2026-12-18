import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/language.dart';
import 'package:koottu/core/session.dart';
import 'package:koottu/core/theme.dart';
import 'package:koottu/features/guided_questions.dart';
import 'package:koottu/features/onboarding.dart';
import 'package:koottu_io/koottu_io.dart' as io;

class _Store extends Fake implements io.LocalRecords {
  final values = <String, String>{};

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _Session extends Session {
  @override
  final _Store syncStore = _Store();
}

Map<String, String> catalog(String code) => Map<String, String>.from(
  jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync()),
);

List<String> placeholders(String value) =>
    RegExp(r'\{[^{}]*\}').allMatches(value).map((match) => match[0]!).toList()
      ..sort();

void main() {
  final english = catalog('en');
  for (final code in Words.languageNames.keys) {
    test('$code has every label and formatting argument', () {
      final labels = catalog(code);
      expect(labels.keys, unorderedEquals(english.keys));
      expect(labels['@@locale'], code);
      // A quantity followed by a displayed unit is a structured order, even
      // when the unit has multiple words or a non-joining character.
      for (final entry in const {
        'pack': ['unitPack', 'intakePack'],
        'portion': ['unitPortion', 'intakePortion'],
        'piece': ['pieceUnit', 'intakePiece'],
        'box': ['unitBox', 'intakeBox'],
        'kg': ['intakeKg'],
        'set': ['unitSet', 'intakeSet'],
      }.entries) {
        for (final key in entry.value) {
          final unit = labels[key]!;
          expect(normalizeUnit(unit), entry.key, reason: key);
          expect(compoundReply.hasMatch('20 $unit'), isTrue, reason: key);
        }
      }
      for (final entry in english.entries) {
        final key = entry.key, value = labels[key]!;
        expect(value.trim(), isNotEmpty, reason: key);
        expect(value, isNot(contains('\uFFFD')), reason: key);
        expect(placeholders(value), placeholders(entry.value), reason: key);
      }
      expect(const WordsDelegate().isSupported(Locale(code, 'IN')), isTrue);
      expect(
        GlobalMaterialLocalizations.delegate.isSupported(Locale(code)),
        isTrue,
      );
    });
  }

  testWidgets(
    'The menu switches live and saves every native language on a narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final session = _Session();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWith((_) => session)],
          child: Consumer(
            builder: (context, ref, _) => MaterialApp(
              theme: theme(),
              locale: Locale(ref.watch(sessionProvider).language),
              supportedLocales: Words.locales,
              localizationsDelegates: const [
                WordsDelegate(),
                ...GlobalMaterialLocalizations.delegates,
              ],
              home: const Welcome(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final code in ['ta', 'kn', 'te', 'ml', 'hi', 'en']) {
        await tester.tap(find.byType(LanguageMenu));
        await tester.pumpAndSettle();
        final picker = find.byType(CheckedPopupMenuItem<String>);
        expect(picker, findsNWidgets(Words.languageNames.length));
        final choice = find.byWidgetPredicate(
          (widget) =>
              widget is CheckedPopupMenuItem<String> && widget.value == code,
        );
        expect(
          find.descendant(
            of: choice,
            matching: find.text(Words.languageNames[code]!),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(choice);
        await tester.pumpAndSettle();
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(session.language, code);
        expect(session.syncStore.values['language'], code);
        expect(find.text(catalog(code)['welcome']!), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
